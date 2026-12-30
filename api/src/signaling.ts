// Live-stream WebRTC signaling inside the Worker, one Durable Object
// per live room. This replaces the separate Go Fiber + Redis service
// (live-signaling/) and its LIVE_SIGNALING_URL deployment: signaling
// now lives at wss://<api>/v1/live-streams/:id/signaling?role=host|viewer
// with the same message protocol the Flutter app already speaks:
//   server -> joined {viewer_id, ice_servers}, viewer_joined, offer,
//             answer, chat, host_left, viewer_left, error, chat_error
//   client -> ready, offer, answer, ice, chat
//
// Media is still peer-to-peer WebRTC. STUN alone cannot relay media on
// restrictive networks; set ICE_SERVERS_JSON (with a TURN server) as a
// Worker secret/var for reliable connections everywhere.

type Peer = {
  socket: WebSocket;
  role: 'host' | 'viewer';
  viewerId: string;
  lastChatAt: number;
  ready: boolean;
};

const STICKERS = new Set(['heart', 'laugh', 'clap', 'fire', 'share']);
const DEFAULT_ICE = [
  {
    urls: [
      'stun:stun.l.google.com:19302',
      'stun:stun1.l.google.com:19302',
      'stun:stun2.l.google.com:19302',
      'stun:stun.cloudflare.com:3478',
    ],
  },
];

export function iceServers(env: { ICE_SERVERS_JSON?: string }): unknown {
  if (!env.ICE_SERVERS_JSON) return DEFAULT_ICE;
  try {
    const parsed = JSON.parse(env.ICE_SERVERS_JSON);
    return Array.isArray(parsed) && parsed.length > 0 ? parsed : DEFAULT_ICE;
  } catch {
    return DEFAULT_ICE;
  }
}

export class LiveRoom {
  private peers = new Map<WebSocket, Peer>();
  private streamId = '';

  constructor(
    private state: DurableObjectState,
    private env: {
      SUPABASE_URL?: string;
      SUPABASE_SERVICE_ROLE_KEY?: string;
    },
  ) {}

  // If the host leaves without tapping End live (back button, app
  // killed, connection lost), the host socket closes and this alarm
  // ends the stream in the database after a short reconnect grace
  // period, so it never stays "live" forever.
  async alarm(): Promise<void> {
    if (this.host() || !this.streamId) return;
    const base = this.env.SUPABASE_URL?.replace(/\/$/, '');
    const key = this.env.SUPABASE_SERVICE_ROLE_KEY;
    if (!base || !key) return;
    try {
      await fetch(
        `${base}/rest/v1/live_streams?id=eq.${encodeURIComponent(this.streamId)}&status=in.(starting,live)`,
        {
          method: 'PATCH',
          headers: {
            apikey: key,
            Authorization: `Bearer ${key}`,
            'Content-Type': 'application/json',
            Prefer: 'return=minimal',
          },
          body: JSON.stringify({
            status: 'ended',
            ended_at: new Date().toISOString(),
          }),
        },
      );
    } catch {
      // Best effort; the app also ends the stream on exit.
    }
  }

  private host(): Peer | undefined {
    for (const peer of this.peers.values()) {
      if (peer.role === 'host') return peer;
    }
    return undefined;
  }

  private send(peer: Peer, message: Record<string, unknown>) {
    try {
      peer.socket.send(JSON.stringify(message));
    } catch {
      // Socket already gone; close handler cleans up.
    }
  }

  private broadcast(message: Record<string, unknown>, except?: Peer) {
    for (const peer of this.peers.values()) {
      if (peer !== except) this.send(peer, message);
    }
  }

  async fetch(request: Request): Promise<Response> {
    if (request.headers.get('Upgrade') !== 'websocket') {
      return new Response('Expected WebSocket', { status: 426 });
    }
    const url = new URL(request.url);
    const match = url.pathname.match(/\/live-streams\/([^/]+)\/signaling/);
    if (match) this.streamId = decodeURIComponent(match[1]);
    const role = url.searchParams.get('role');
    if (role === 'host') {
      // Host is (back) here: cancel any pending auto-end.
      await this.state.storage.deleteAlarm();
    }
    const userId = request.headers.get('x-linkup-user-id') ?? '';
    if ((role !== 'host' && role !== 'viewer') || !userId) {
      return new Response('Invalid signaling request', { status: 400 });
    }
    // A reconnecting host replaces its stale socket instead of being
    // rejected; viewers may wait in the room until the host arrives,
    // so joining never fails just because the host is reconnecting.
    const staleHost = role === 'host' ? this.host() : undefined;
    if (staleHost) {
      this.peers.delete(staleHost.socket);
      try {
        staleHost.socket.close(1000, 'replaced');
      } catch {
        // Already closed.
      }
    }

    const pair = new WebSocketPair();
    const [client, server] = [pair[0], pair[1]];
    server.accept();
    const peer: Peer = {
      socket: server,
      role,
      viewerId: role === 'viewer' ? crypto.randomUUID() : '',
      lastChatAt: 0,
      ready: false,
    };
    this.peers.set(server, peer);

    let ice: unknown = DEFAULT_ICE;
    try {
      ice = JSON.parse(request.headers.get('x-linkup-ice') ?? 'null') ?? DEFAULT_ICE;
    } catch {
      ice = DEFAULT_ICE;
    }
    this.send(peer, { type: 'joined', viewer_id: peer.viewerId, ice_servers: ice });
    if (role === 'host') {
      // Viewers who arrived first are already waiting; connect them now.
      for (const other of this.peers.values()) {
        if (other.role === 'viewer' && other.ready) {
          this.send(peer, { type: 'viewer_joined', viewer_id: other.viewerId });
        }
      }
    }

    server.addEventListener('message', (event) => {
      this.onMessage(peer, userId, event.data);
    });
    const cleanup = () => {
      if (!this.peers.delete(server)) return;
      if (peer.role === 'host') {
        // Host gone without End live: end the stream in the database
        // after 15s unless the host reconnects first.
        void this.state.storage.setAlarm(Date.now() + 15_000);
        this.broadcast({ type: 'host_left' });
        for (const other of this.peers.values()) {
          try {
            other.socket.close(1000, 'host left');
          } catch {
            // Already closed.
          }
        }
        this.peers.clear();
      } else {
        const host = this.host();
        if (host) this.send(host, { type: 'viewer_left', viewer_id: peer.viewerId });
      }
    };
    server.addEventListener('close', cleanup);
    server.addEventListener('error', cleanup);

    return new Response(null, { status: 101, webSocket: client });
  }

  private onMessage(peer: Peer, userId: string, raw: unknown) {
    let message: Record<string, unknown>;
    try {
      message = JSON.parse(typeof raw === 'string' ? raw : '');
    } catch {
      this.send(peer, { type: 'error', error: 'Invalid message' });
      return;
    }
    const type = message.type;

    if (type === 'ready' && peer.role === 'viewer') {
      peer.ready = true;
      const host = this.host();
      if (host) this.send(host, { type: 'viewer_joined', viewer_id: peer.viewerId });
      return;
    }

    if (type === 'offer' && peer.role === 'host') {
      const target = [...this.peers.values()].find(
        (candidate) =>
          candidate.role === 'viewer' && candidate.viewerId === message.viewer_id,
      );
      if (target && typeof message.sdp === 'string') {
        this.send(target, { type: 'offer', sdp: message.sdp });
      }
      return;
    }

    if (type === 'answer' && peer.role === 'viewer') {
      const host = this.host();
      if (host && typeof message.sdp === 'string') {
        this.send(host, {
          type: 'answer',
          viewer_id: peer.viewerId,
          sdp: message.sdp,
        });
      }
      return;
    }

    if (type === 'ice' && typeof message.candidate === 'string' && message.candidate) {
      // ICE trickle: forward each candidate as it is gathered, in
      // whichever direction it is travelling.
      const ice = {
        candidate: message.candidate,
        sdp_mid: typeof message.sdp_mid === 'string' ? message.sdp_mid : null,
        sdp_m_line_index:
          typeof message.sdp_m_line_index === 'number'
            ? message.sdp_m_line_index
            : null,
      };
      if (peer.role === 'host') {
        const target = [...this.peers.values()].find(
          (candidate) =>
            candidate.role === 'viewer' && candidate.viewerId === message.viewer_id,
        );
        if (target) this.send(target, { type: 'ice', ...ice });
      } else {
        const host = this.host();
        if (host) {
          this.send(host, { type: 'ice', viewer_id: peer.viewerId, ...ice });
        }
      }
      return;
    }

    if (type === 'chat') {
      const now = Date.now();
      if (now - peer.lastChatAt < 400) {
        this.send(peer, { type: 'chat_error', error: 'Slow down' });
        return;
      }
      const kind = message.kind;
      if (kind === 'text') {
        const text = typeof message.text === 'string' ? message.text.trim() : '';
        if (!text || text.length > 500) {
          this.send(peer, { type: 'chat_error', error: 'Invalid chat text' });
          return;
        }
        peer.lastChatAt = now;
        this.broadcast({
          type: 'chat',
          kind: 'text',
          text,
          sender_id: userId,
          sender_role: peer.role,
          sent_at: new Date(now).toISOString(),
        });
      } else if (kind === 'sticker') {
        const sticker = typeof message.sticker === 'string' ? message.sticker : '';
        if (!STICKERS.has(sticker)) {
          this.send(peer, { type: 'chat_error', error: 'Invalid sticker' });
          return;
        }
        peer.lastChatAt = now;
        this.broadcast({
          type: 'chat',
          kind: 'sticker',
          sticker,
          sender_id: userId,
          sender_role: peer.role,
          sent_at: new Date(now).toISOString(),
        });
      }
    }
  }
}
