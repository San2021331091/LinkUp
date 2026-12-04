# LinkUp live signaling

This standalone Go Fiber service relays WebRTC offer and answer SDP between a
live host and authenticated viewers. Media travels directly between peers;
the service does not carry video or audio. It supports multiple viewers by
creating one WebRTC peer connection per viewer on the host device.

## Configure and run

Set these server environment variables:

- `SUPABASE_URL`: project URL.
- `SUPABASE_ANON_KEY`: key used to validate the user's access token.
- `SUPABASE_SERVICE_ROLE_KEY`: key used only by the server to verify stream
  ownership and live status. Keep this secret off client devices.
- `REDIS_URL`: connection URL for a Redis-compatible service. Pub/Sub relays
  signaling between instances, and a short-lived Redis lease tracks the host.
- `ICE_SERVERS_JSON`: optional JSON array in the WebRTC `iceServers` format.
  Include a TURN server and its credentials for networks where direct ICE
  connections fail. If omitted, the service supplies Google's public STUN
  server, which does not relay media.
- `PORT`: optional HTTP port (defaults to `8080`).

For local development, the server reads only these variables from the
repository-root `.env` when they are not already set in the process environment.
Vercel uses its project environment settings instead.

Example:

```sh
cd live-signaling
go mod tidy
SUPABASE_URL=https://your-project.supabase.co \
SUPABASE_ANON_KEY=your-public-key \
SUPABASE_SERVICE_ROLE_KEY=your-service-role-key \
REDIS_URL=rediss://default:your-password@your-redis-host:6379 \
'ICE_SERVERS_JSON=[{"urls":"stun:stun.l.google.com:19302"},{"urls":"turn:turn.example.com:3478","username":"turn-user","credential":"turn-password"}]' \
go run .
```

## Deploy to Vercel

Create a Vercel project with `live-signaling` as its root directory. The
included `vercel.json` selects Vercel's Go runtime. Add `SUPABASE_URL`,
`SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY`, `REDIS_URL`, and
`ICE_SERVERS_JSON` as server environment variables before deploying. A Redis
service from the Vercel Marketplace or any compatible Redis provider can be
used. Do not expose the service-role key or Redis URL in client configuration.
The root `GET /` route returns a plain-text service message; `GET /health`
returns a JSON health response.

Vercel WebSocket connections are bounded by the function duration and may
close when that limit is reached. The mobile app currently does not reconnect
live sessions automatically, so treat this as a preview deployment until
reconnection behavior is added and the selected Vercel plan's limits are
confirmed.

After deployment, set the app's
`LIVE_SIGNALING_URL` to the service's HTTPS origin (for example,
`https://live-signaling.example.com`). The app adds `/ws` automatically.
Re-run `dart run tool/prepare_client_config.dart` after changing the app `.env`
so `assets/.env.client` receives the public signaling URL.

## Protocol

The app connects to `/ws?room=<live-stream-id>&role=host|viewer` and sends its
Supabase access token in the `Authorization` handshake header. The service
checks the stream row before admitting a host or viewer. A `joined` message
provides ICE server configuration. Viewers send `ready`; the host then sends
each viewer an SDP `offer`, and that viewer returns an SDP `answer`. The app
waits for ICE gathering before exchanging SDP, so candidates are included in
the descriptions. Redis Pub/Sub lets separate service instances relay these
messages, while host presence is tracked with an expiring lease. Connected
participants can also send text chat messages (up to 500 characters) and the
server-approved `heart`, `laugh`, `clap`, `fire`, and `share` sticker reactions.
The service stamps the authenticated sender ID and relays chat through Redis
to everyone in the room. Live chat is temporary and is not stored as video or
comment history.
