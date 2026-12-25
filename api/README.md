# LinkUp API (Hono on Cloudflare Workers)

Replaces all Supabase Edge Functions. Supabase remains for Auth,
database, realtime, and RLS; every privileged/server-secret operation
now goes through this Worker.

## Routes

| Route | Was |
|---|---|
| `GET /health` | new |
| `POST /v1/videos/upload-signature` | sign-cloudinary-upload |
| `POST /v1/videos` | publish-video |
| `POST /v1/videos/:id/notify` | notify-new-reel |
| `POST /v1/live-streams` | create-live-stream |
| `POST /v1/live-streams/:id/activate` | activate-live-stream |
| `POST /v1/live-streams/:id/end` | end-live-stream |
| `GET /v1/live-streams/:id/signaling?role=host\|viewer` (WebSocket) | Go live-signaling service |
| `POST /v1/ai/chat` | linkup-ai chat |
| `POST /v1/ai/search` | linkup-ai search |
| `POST /v1/ai/image` | generate-linkup-image (Workers AI binding) |
| `POST /v1/ai/profile-image` | new |
| `POST /v1/ai/video` | generate-linkup-video |
| `GET /v1/music/search?source=jamendo\|jiosaavn&q=` | new |
| `GET /v1/recommendation/weights` | trained PyTorch weights from GitHub Actions, hand-set fallback |
| `DELETE /v1/admin/users/:id` | admin delete |
| `GET /webhooks/admob/reward` | admob-reward-callback |

All `/v1` routes need `Authorization: Bearer <Supabase access token>`.

## Secrets (set on Cloudflare, never in the app)

```powershell
cd E:\LinkUp\api
npm install
npx wrangler secret put SUPABASE_URL
npx wrangler secret put SUPABASE_ANON_KEY
npx wrangler secret put SUPABASE_SERVICE_ROLE_KEY
npx wrangler secret put CLOUDINARY_URL
npx wrangler secret put FIREBASE_SERVICE_ACCOUNT
npx wrangler secret put OPENROUTER_API_KEY
npx wrangler secret put TAVILY_API_KEY
npx wrangler secret put MAGICHOUR_API_KEY
npx wrangler secret put JAMENDO_CLIENT_ID
npx wrangler secret put ADMOB_REWARDED_AD_UNIT_ID
```

Optional: `OPENROUTER_MODEL`, and `ICE_SERVERS_JSON` with a TURN server
for live streams on restrictive networks (STUN-only can fail to
connect some viewers; media is peer-to-peer WebRTC).

Workers AI image generation uses the `AI` binding — no Cloudflare
account ID or API token secret is needed for it anymore.

## Deploy

```powershell
cd E:\LinkUp\api
npm run check
npm run deploy
```

Then set the deployed URL in the app config as `LINKUP_API_URL`
(root `.env`, then `dart run tool/prepare_client_config.dart`), and
update the AdMob SSV callback URL to
`https://<worker>/webhooks/admob/reward`.

Live signaling no longer needs `LIVE_SIGNALING_URL`, Redis, or the Go
service. The app derives `wss://<worker>/v1/live-streams/:id/signaling`
from `LINKUP_API_URL`.
