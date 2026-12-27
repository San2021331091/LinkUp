#!/usr/bin/env python3
"""Recheck LinkUp Live TV channels with ffprobe.

Pass = ffprobe reports at least one video stream for the channel.

Default (segment) mode: fetch manifest -> variant -> first media segment
(plus fMP4 init segment / AES-128 decryption when present), then run
ffprobe on those bytes. This is used on Muse's VM, where ffprobe cannot
open https URLs directly through the egress proxy (even a known-good
public test stream fails there), while normal https fetching works.

--direct mode: run `ffprobe -show_streams -show_format <url>` on the URL
itself. Use this on a normal PC/network (e.g. in Bangladesh, where
geo-blocked results are also correct for the app's users).

Probes each unique URL once and maps results back to all channels using
it. Checkpoints to JSONL; rerunning resumes. --retry-failures re-probes
only failures from an existing results file.

Usage:
  python3 check_channels_ffprobe.py input.json results.jsonl
      [--sample N] [--workers 32] [--timeout 12] [--direct]
      [--retry-failures]
"""
import argparse, json, random, re, subprocess, time
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path
from urllib.parse import urljoin

import requests

UA = {"User-Agent": "Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 "
                    "(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36"}
SEG_CAP = 256 * 1024

def ffprobe_bytes(data):
    try:
        r = subprocess.run(
            ["ffprobe", "-v", "error", "-analyzeduration", "3000000",
             "-probesize", "262144", "-show_streams", "-show_format",
             "-of", "json", "pipe:0"],
            input=data, capture_output=True, timeout=20)
    except subprocess.TimeoutExpired:
        return {"ok": False, "reason": "ffprobe_timeout"}
    return parse_ffprobe(r)

def parse_ffprobe(r):
    if r.returncode != 0:
        err = (r.stderr or b"").decode("utf-8", "ignore").strip().splitlines()
        return {"ok": False, "reason": "ffprobe_error",
                "error": (err[-1][:200] if err else f"exit {r.returncode}")}
    try:
        data = json.loads(r.stdout or b"{}")
    except json.JSONDecodeError:
        return {"ok": False, "reason": "bad_json"}
    streams = data.get("streams", [])
    video = [s for s in streams if s.get("codec_type") == "video"]
    audio = [s for s in streams if s.get("codec_type") == "audio"]
    if not video:
        return {"ok": False, "reason": "no_video_stream",
                "streams": [s.get("codec_type") for s in streams]}
    v = video[0]
    return {"ok": True, "reason": "ok", "video_codec": v.get("codec_name"),
            "width": v.get("width"), "height": v.get("height"),
            "audio_codec": audio[0].get("codec_name") if audio else None,
            "format": (data.get("format") or {}).get("format_name")}

def probe_direct(url, headers, timeout):
    cmd = ["ffprobe", "-v", "error", "-rw_timeout", str(int(timeout * 1e6)),
           "-analyzeduration", "5000000", "-probesize", "1000000"]
    if headers:
        cmd += ["-headers", "".join(f"{k}: {v}\r\n" for k, v in headers.items())]
    cmd += ["-show_streams", "-show_format", "-of", "json", url]
    try:
        r = subprocess.run(cmd, capture_output=True, timeout=timeout + 10)
    except subprocess.TimeoutExpired:
        return {"ok": False, "reason": "timeout"}
    if r.returncode != 0:
        err = (r.stderr or b"").decode("utf-8", "ignore").strip().splitlines()
        err = err[-1][:200] if err else f"exit {r.returncode}"
        m = re.search(r"Server returned (\d{3})", err)
        return {"ok": False, "reason": f"http_{m.group(1)}" if m else "error",
                "error": err}
    return parse_ffprobe(r)

def fetch(session, url, headers, timeout, cap=None):
    r = session.get(url, headers={**UA, **(headers or {})},
                    timeout=timeout, stream=True)
    if r.status_code != 200:
        r.close()
        raise HttpError(r.status_code)
    if cap is None:
        return r.content
    buf = b""
    for chunk in r.iter_content(65536):
        buf += chunk
        if len(buf) >= cap:
            break
    r.close()
    return buf[:cap]

class HttpError(Exception):
    def __init__(self, code): self.code = code

def decrypt_aes128(data, key, iv_hex):
    data = data[:len(data) // 16 * 16]
    r = subprocess.run(
        ["openssl", "enc", "-d", "-aes-128-cbc", "-K", key.hex(),
         "-iv", iv_hex, "-nopad"],
        input=data, capture_output=True, timeout=20)
    return r.stdout if r.returncode == 0 else b""

def probe_segment(session, url, headers, timeout):
    man = fetch(session, url, headers, timeout, cap=2 * 1024 * 1024)
    text = man.decode("utf-8", "ignore")
    if "#EXTM3U" not in text:
        # Not a playlist: probe the bytes directly (e.g. raw TS / mp4).
        return ffprobe_bytes(man[:SEG_CAP])
    lines = text.splitlines()
    variants = []
    for i, l in enumerate(lines):
        if l.startswith("#EXT-X-STREAM-INF"):
            m = re.search(r"BANDWIDTH=(\d+)", l)
            uri = next((x.strip() for x in lines[i + 1:]
                        if x.strip() and not x.startswith("#")), None)
            if uri:
                variants.append((int(m.group(1)) if m else 0, urljoin(url, uri)))
    playlists = [(url, text)]
    if variants:
        variants.sort(reverse=True)
        playlists = []
        for _, vurl in variants[:2]:  # highest bandwidth first, fall back
            try:
                vtext = fetch(session, vurl, headers, timeout,
                              cap=2 * 1024 * 1024).decode("utf-8", "ignore")
                playlists.append((vurl, vtext))
            except Exception:
                continue
        if not playlists:
            return {"ok": False, "reason": "variant_fetch_failed"}
    last = {"ok": False, "reason": "no_segment"}
    for base, ptext in playlists:
        try:
            segs = [urljoin(base, l.strip()) for l in ptext.splitlines()
                    if l.strip() and not l.startswith("#")]
            if not segs:
                continue
            data = b""
            init = re.search(r'#EXT-X-MAP:URI="([^"]+)"', ptext)
            if init:
                data += fetch(session, urljoin(base, init.group(1)),
                              headers, timeout, cap=SEG_CAP)
            seg = fetch(session, segs[0], headers, timeout, cap=SEG_CAP)
            key_m = re.search(r'#EXT-X-KEY:METHOD=AES-128,URI="([^"]+)"'
                              r'(?:,IV=0x([0-9a-fA-F]+))?', ptext)
            if key_m:
                key = fetch(session, urljoin(base, key_m.group(1)),
                            headers, timeout, cap=1024)
                if key_m.group(2):
                    iv = key_m.group(2).rjust(32, "0")
                else:
                    seq = re.search(r"#EXT-X-MEDIA-SEQUENCE:(\d+)", ptext)
                    iv = f"{int(seq.group(1)) if seq else 0:032x}"
                seg = decrypt_aes128(seg, key[:16], iv)
                if not seg:
                    last = {"ok": False, "reason": "decrypt_failed"}
                    continue
            elif "#EXT-X-KEY" in ptext and "METHOD=NONE" not in ptext:
                last = {"ok": False, "reason": "unsupported_encryption"}
                continue
            result = ffprobe_bytes(data + seg)
            if result["ok"]:
                return result
            last = result
        except HttpError as e:
            last = {"ok": False, "reason": f"http_{e.code}"}
        except requests.Timeout:
            last = {"ok": False, "reason": "timeout"}
        except requests.RequestException as e:
            last = {"ok": False, "reason": "fetch_error",
                    "error": str(e)[:200]}
    return last

def probe(url, headers, timeout, direct):
    t0 = time.time()
    try:
        if direct:
            r = probe_direct(url, headers, timeout)
        else:
            with requests.Session() as s:
                r = probe_segment(s, url, headers, timeout)
    except HttpError as e:
        r = {"ok": False, "reason": f"http_{e.code}"}
    except requests.Timeout:
        r = {"ok": False, "reason": "timeout"}
    except requests.RequestException as e:
        r = {"ok": False, "reason": "fetch_error", "error": str(e)[:200]}
    except Exception as e:  # keep the bulk run alive
        r = {"ok": False, "reason": "checker_error",
             "error": f"{type(e).__name__}: {e}"[:200]}
    r["secs"] = round(time.time() - t0, 2)
    r["url"] = url
    return r

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("input"); ap.add_argument("results")
    ap.add_argument("--sample", type=int, default=0)
    ap.add_argument("--workers", type=int, default=32)
    ap.add_argument("--timeout", type=float, default=12)
    ap.add_argument("--direct", action="store_true")
    ap.add_argument("--retry-failures", action="store_true")
    ap.add_argument("--shuffle", action="store_true",
                    help="spread same-CDN channels out (seeded)")
    a = ap.parse_args()

    data = json.loads(Path(a.input).read_text())
    channels = [(cat, c) for cat, chs in data["categories"].items()
                for c in chs]
    uniq = {}
    for _, c in channels:
        uniq.setdefault(c["url"], c.get("headers") or {})
    urls = list(uniq)
    if a.sample:
        step = max(1, len(urls) // a.sample)
        urls = urls[::step][:a.sample]
    if a.shuffle and not a.sample:
        random.Random(42).shuffle(urls)
    print(f"channels={len(channels)} unique_urls={len(uniq)} "
          f"probing={len(urls)} mode={'direct' if a.direct else 'segment'}",
          flush=True)

    done, rp = {}, Path(a.results)
    if rp.exists() and not a.sample:
        for line in rp.read_text().splitlines():
            if line.strip():
                r = json.loads(line); done[r["url"]] = r
    if a.retry_failures:
        urls = [u for u in urls if u in done and not done[u]["ok"]]
        done = {u: r for u, r in done.items() if r["ok"]}
        print(f"retrying failures={len(urls)}", flush=True)
    else:
        urls = [u for u in urls if u not in done]
    print(f"already_done={len(done)} remaining={len(urls)}", flush=True)

    mode = "w" if (a.sample or a.retry_failures) else "a"
    t0, n = time.time(), 0
    ok = sum(1 for r in done.values() if r["ok"])
    with rp.open(mode) as out:
        if a.retry_failures:
            for r in done.values():
                out.write(json.dumps(r) + "\n")
            out.flush()
        with ThreadPoolExecutor(max_workers=a.workers) as ex:
            futs = {ex.submit(probe, u, uniq[u], a.timeout, a.direct): u
                    for u in urls}
            for f in as_completed(futs):
                r = f.result()
                out.write(json.dumps(r) + "\n"); out.flush()
                n += 1; ok += 1 if r["ok"] else 0
                if n % 100 == 0 or n == len(urls):
                    print(f"{n}/{len(urls)} ok_so_far={ok} "
                          f"elapsed={time.time() - t0:.0f}s", flush=True)
    print(f"DONE probed={n} ok_total={ok} elapsed={time.time() - t0:.0f}s",
          flush=True)

if __name__ == "__main__":
    main()
