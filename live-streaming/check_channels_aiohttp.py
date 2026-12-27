#!/usr/bin/env python3
"""Fast LinkUp Live TV checker (aiohttp).

Rules (Vibe, 2026-12-26):
  1. Remove http:// (non-https) streams and plain-IP hosts.
  2. Remove Pluto TV channels (name/url contains 'pluto', or jmp2.uk/plu-*).
  3. aiohttp-test the rest end to end: manifest -> variant -> first segment.
     Keep only 200/206 all the way to a real segment, https+domain at
     every step (redirects, variant and segment included).

Usage: python check_channels_aiohttp.py input.json output.json [--limit N]
Requires: pip install aiohttp
"""
import argparse
import asyncio
import ipaddress
import json
import re
import sys
import time
from urllib.parse import urljoin, urlparse

import aiohttp

DEFAULT_UA = ("Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 "
              "(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36")
TIMEOUT = aiohttp.ClientTimeout(total=25, connect=10, sock_read=12)


def is_https_domain(url: str) -> bool:
    u = urlparse(url or "")
    if u.scheme != "https" or not u.hostname:
        return False
    try:
        ipaddress.ip_address(u.hostname)
        return False
    except ValueError:
        return True


def is_pluto(channel) -> bool:
    blob = f"{channel.get('name','')} {channel.get('url','')}".lower()
    return "pluto" in blob or "/plu-" in blob or "stitcher" in blob


async def fetch(session, url, headers, max_bytes=262144, range_header=False):
    h = dict(headers)
    if range_header:
        h["Range"] = "bytes=0-65535"
    async with session.get(url, headers=h, timeout=TIMEOUT,
                           allow_redirects=True) as r:
        body = b""
        async for chunk in r.content.iter_chunked(16384):
            body += chunk
            if len(body) >= max_bytes:
                break
        return r.status, str(r.url), r.headers.get("Content-Type", ""), body


def lines_of(body: bytes):
    return [ln.strip() for ln in body.decode("utf-8", "ignore").splitlines() if ln.strip()]


async def check_one(session, sem, channel):
    headers = {"User-Agent": DEFAULT_UA}
    headers.update(channel.get("headers") or {})
    async with sem:
        last = ""
        for attempt in range(2):
            try:
                status, final_url, ctype, body = await fetch(session, channel["url"], headers)
                if status not in (200, 206):
                    return False, f"manifest HTTP {status}"
                if not is_https_domain(final_url):
                    return False, "manifest redirects to http/IP"
                lines = lines_of(body)
                if not lines or not lines[0].startswith("#EXTM3U"):
                    if body and any(t in ctype for t in ("video", "octet", "flv")):
                        return True, f"direct stream {status}"
                    return False, f"not a playlist ({ctype or 'no content-type'})"

                variant = None
                for i, ln in enumerate(lines):
                    if ln.startswith("#EXT-X-STREAM-INF"):
                        variant = next((urljoin(final_url, n) for n in lines[i + 1:]
                                        if not n.startswith("#")), None)
                        break
                media_url, media_lines = final_url, lines
                if variant:
                    if not is_https_domain(variant):
                        return False, "variant is http/IP"
                    status, media_url, ctype, body = await fetch(session, variant, headers)
                    if status not in (200, 206):
                        return False, f"variant HTTP {status}"
                    if not is_https_domain(media_url):
                        return False, "variant redirects to http/IP"
                    media_lines = lines_of(body)
                    if not media_lines or not media_lines[0].startswith("#EXTM3U"):
                        return False, "variant is not a playlist"

                segment = None
                for ln in media_lines:
                    if ln.startswith("#EXT-X-MAP:"):
                        m = re.search(r'URI="([^"]+)"', ln)
                        if m:
                            segment = urljoin(media_url, m.group(1))
                            break
                    if not ln.startswith("#"):
                        segment = urljoin(media_url, ln)
                        break
                if not segment:
                    return False, "no segment in playlist"
                if not is_https_domain(segment):
                    return False, "segment is http/IP"
                status, seg_final, ctype, body = await fetch(
                    session, segment, headers, max_bytes=65536, range_header=True)
                if status not in (200, 206):
                    return False, f"segment HTTP {status}"
                if not is_https_domain(seg_final):
                    return False, "segment redirects to http/IP"
                if not body or body.lstrip()[:1] == b"<":
                    return False, "segment body empty/HTML"
                return True, f"ok manifest+segment {status}"
            except (asyncio.TimeoutError, aiohttp.ClientError) as e:
                last = f"{type(e).__name__}: {str(e)[:100]}"
                if attempt == 0 and isinstance(
                        e, (asyncio.TimeoutError, aiohttp.ClientConnectorError,
                            aiohttp.ServerDisconnectedError,
                            aiohttp.ConnectionTimeoutError,
                            aiohttp.ServerTimeoutError)):
                    await asyncio.sleep(0.5)
                    continue
                return False, last
        return False, last


async def main_async(args):
    data = json.load(open(args.input, encoding="utf-8"))
    total = removed_http_ip = removed_pluto = 0
    candidates = []
    for cat, channels in data["categories"].items():
        for idx, ch in enumerate(channels):
            total += 1
            if not is_https_domain(ch.get("url", "")):
                removed_http_ip += 1
            elif is_pluto(ch):
                removed_pluto += 1
            else:
                candidates.append((cat, idx, ch))
    if args.limit:
        candidates = candidates[: args.limit]
    print(f"total={total} removed_http_ip={removed_http_ip} "
          f"removed_pluto={removed_pluto} to_test={len(candidates)}", flush=True)

    sem = asyncio.Semaphore(args.concurrency)
    connector = aiohttp.TCPConnector(limit=args.concurrency, ssl=True)
    started = time.time()
    results = {}
    done = valid = 0
    async with aiohttp.ClientSession(connector=connector, trust_env=True) as session:
        tasks = {asyncio.create_task(check_one(session, sem, ch)): (cat, idx, ch)
                 for cat, idx, ch in candidates}
        for coro in asyncio.as_completed(tasks):
            ok, reason = await coro
            # as_completed loses identity; recover via done tasks below
            done += 1
            valid += 1 if ok else 0
            if done % 200 == 0 or done == len(candidates):
                print(f"{done}/{len(candidates)} tested, valid~{valid}, "
                      f"{time.time()-started:.0f}s", flush=True)
        # collect exact results (tasks are all done now)
        for task, (cat, idx, ch) in tasks.items():
            results[(cat, idx)] = task.result()

    valid = sum(1 for ok, _ in results.values() if ok)
    out_categories, report = {}, []
    for cat, channels in data["categories"].items():
        kept = []
        for idx, ch in enumerate(channels):
            if (cat, idx) not in results:
                continue
            ok, reason = results[(cat, idx)]
            report.append({"category": cat, "name": ch["name"], "url": ch["url"],
                           "valid": ok, "reason": reason})
            if ok:
                kept.append(ch)
        out_categories[cat] = kept

    out = {
        "checked_at": time.strftime("%Y-%m-%d"),
        "source": (f"{total} channels from previous list; removed {removed_http_ip} "
                   f"http/IP and {removed_pluto} Pluto TV; aiohttp-tested "
                   f"{len(candidates)} https+domain streams manifest+variant+segment, "
                   f"kept {valid} valid"),
        "categories": out_categories,
    }
    with open(args.output, "w", encoding="utf-8") as f:
        json.dump(out, f, ensure_ascii=False, indent=1)
    if args.report:
        with open(args.report, "w", encoding="utf-8") as f:
            json.dump(report, f, ensure_ascii=False, indent=1)
    print("kept per category:", {k: len(v) for k, v in out_categories.items()})
    print(f"VALID={valid} INVALID={len(candidates)-valid} "
          f"REMOVED_HTTP_IP={removed_http_ip} REMOVED_PLUTO={removed_pluto} "
          f"TIME={time.time()-started:.0f}s")
    return 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("input")
    ap.add_argument("output")
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--concurrency", type=int, default=100)
    ap.add_argument("--report", default="")
    args = ap.parse_args()
    return asyncio.run(main_async(args))


if __name__ == "__main__":
    sys.exit(main())
