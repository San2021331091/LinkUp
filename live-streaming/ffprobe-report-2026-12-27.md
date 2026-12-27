# LinkUp Live TV ffprobe recheck — 2026-12-27

Method: direct `ffprobe <url>` cannot open https streams from Muse's computer (network proxy; even a known-good public test stream fails). Each channel's manifest, highest-bandwidth variant (with one fallback variant), and first media segment were fetched, then ffprobe ran on the segment bytes (fMP4 init segment and AES-128 decryption handled). Pass = ffprobe found a video stream. Failures were retried once at lower concurrency. First run at 48 concurrent checks saturated the network and was discarded; the reported run used 24 concurrent, shuffled order.

Checked from Muse's network, not Bangladesh. Geo-blocked channels can fail here and work in Bangladesh, or pass here and fail there.

## Result

- Channels: **1,400 / 1,457 pass**, 57 fail
- Unique URLs: **1,359 / 1,416 pass**, 57 fail (41 duplicate URLs across categories)
- Video codecs (unique): h264 1,354, hevc 5
- Heights (unique, top): 1080p 723, 720p 416, 576p 86, 480p 27, 396p 25, 360p 21
- Ekushey TV and Ananda TV both pass (h264; Ekushey segment is 1920x1080 despite the 480p name, Ananda 1280x720)

| Category | Pass | Total | Fail |
|---|---:|---:|---:|
| news | 542 | 554 | 12 |
| entertainment | 312 | 326 | 14 |
| movies | 173 | 180 | 7 |
| sports | 148 | 163 | 15 |
| series | 93 | 96 | 3 |
| documentary | 48 | 48 | 0 |
| animation | 27 | 31 | 4 |
| comedy | 28 | 29 | 1 |
| family | 29 | 30 | 1 |

## Failure reasons (unique URLs)

- http_404: 20
- variant_fetch_failed: 16
- unsupported_encryption: 8
- http_403: 5
- ffprobe_error: 3
- fetch_error: 3
- no_video_stream: 1
- http_503: 1

Notes: `unsupported_encryption` (8, incl. Eurosport/Adult Swim) may still play in the app player, which can handle encryption this checker cannot. `http_403`/`variant_fetch_failed` can be geo-blocking or token expiry. `http_404` (20) is the clearest dead-stream signal. 113 passing unique URLs showed no audio stream in the probed segment; some use a separate audio rendition the app combines, so that alone does not mean silent playback. 5 HEVC channels may not play on older Android devices: Sun Surya HD (1080p) (entertainment), ESPN8: The Ocho (1080p) (sports), Red Bull TV BR (1080p) (sports), Love Nature 4K (2160p) (documentary), Naruto (1080p) (animation).

## Failed channels

### news (12)

- 360° News (1080p) — http_403
- ADN TV (720p) — http_404
- Awaaz India TV (720p) — http_404
- Channel 24 (Ukraine) (1080p) — variant_fetch_failed
- El Centro TV (720p) — http_404
- Kohavision — no_video_stream
- Mahua Khabar (1080p) — http_404
- Makan 33 (1080p) — http_403
- News State MP & CHG (1080p) — variant_fetch_failed
- News State Punjab Haryana Himachal (1080p) — variant_fetch_failed
- News State UP & UK (1080p) — variant_fetch_failed
- Prameya News7 (720p) — http_404

### entertainment (14)

- 60 Days In by A&E (1080p) — variant_fetch_failed
- ABC TV Plus (720p) — variant_fetch_failed
- Ace TV (480p) — variant_fetch_failed
- Adult Swim Infomercials (1080p) — unsupported_encryption
- EuroStar (1080p) — variant_fetch_failed
- Gi Television (720p) — http_404
- Hi-YAH! (1080p) — variant_fetch_failed
- Lone Star (1080p) — http_403
- Media Today News HD (1080p) — http_404
- NOW (720p) — variant_fetch_failed
- Oli TV (India) (1080p) — http_404
- PSN (288p) — http_404
- Rede NGT (1080p) — http_404
- Revry LatinX (720p) — variant_fetch_failed

### movies (7)

- AnimationVideoPhoto WebTV (720p) — http_404
- Bollygold (1080p) — variant_fetch_failed
- Bollywood HD Russia (576p) — http_404
- Lollywood HD TV — ffprobe_error
- Maxcine (720p) — http_404
- NH BollyFlix (1080p) — variant_fetch_failed
- Silk Way Cinema (1080p) — http_404

### sports (15)

- CDN Deportes (720p) — variant_fetch_failed
- CRTV (Chile) (720p) — http_404
- DT Play (720p) — http_404
- Eurosport 1 (1080p) — unsupported_encryption
- Eurosport 1 Italy (720p) — unsupported_encryption
- Eurosport 1 Russia (1080p) — http_404
- Eurosport 1 UK (720p) — unsupported_encryption
- Eurosport 2 (1080p) — unsupported_encryption
- Eurosport 2 Italy (540p) — unsupported_encryption
- Eurosport 2 Russia (1080p) — http_404
- Eurosport 2 UK (540p) — unsupported_encryption
- Lazio Style Channel HD (720p) — fetch_error
- Sportitalia Solocalcio (1080p) — fetch_error
- Sportivnyy (1080p) — http_503
- Vinh Long TV 4 (720p) — variant_fetch_failed

### series (3)

- Adult Swim Your Pretty Face Is Going To Hell (1080p) — ffprobe_error
- MST3K (1080p) — http_403
- The Chat Show Channel (1080p) — http_403

### animation (4)

- Adult Swim Primal (1080p) — unsupported_encryption
- Adult Swim The Venture Bros (1080p) — ffprobe_error
- DreamWorks Channel Latin America Brazil (720p) — http_404
- Quantum (1080p) — http_404

### comedy (1)

- 13 Humor (1080p) — fetch_error

### family (1)

- HTVC Family (720p) — variant_fetch_failed

## Files

- `live_tv_channels.ffprobe-pass.json` — candidate list with only the 1,400 passing channels (not yet installed into the app)
- `check_channels_ffprobe.py` — checker; `--direct` runs plain `ffprobe <url>` on a normal network, e.g. on the PC in Bangladesh for geo-accurate results
