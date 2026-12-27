import { Hono } from 'hono';
import { adminClient, canPost, trimmed, uuid, type Api } from './shared.ts';
import { iceServers } from './signaling.ts';
import { dispatchNotification } from './notifications.ts';

// Replaces Supabase Edge Functions:
//   create-live-stream   -> POST /v1/live-streams
//   activate-live-stream -> POST /v1/live-streams/:id/activate
//   end-live-stream      -> POST /v1/live-streams/:id/end
// Plus signaling (was the Go live-signaling service):
//   GET /v1/live-streams/:id/signaling?role=host|viewer  (WebSocket)

export const streams = new Hono<Api>();

const JOIN_CODE_ALPHABET = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

function generateJoinCode(): string {
  const bytes = crypto.getRandomValues(new Uint8Array(8));
  return Array.from(bytes, (byte) => JOIN_CODE_ALPHABET[byte % JOIN_CODE_ALPHABET.length]).join('');
}

streams.post('/', async (c) => {
  const title = trimmed(c.var.body.title);
  if (!title || title.length > 100) {
    return c.json({ error: 'A title of up to 100 characters is required' }, 400);
  }
  if (!(await canPost(c.var.db, c.var.user.id))) {
    return c.json({ error: 'This account cannot start a live stream' }, 403);
  }
  const admin = adminClient(c.env);
  for (let attempt = 0; attempt < 5; attempt += 1) {
    const { data, error } = await admin
      .from('live_streams')
      .insert({
        creator_id: c.var.user.id,
        title,
        status: 'starting',
        join_code: generateJoinCode(),
      })
      .select('id')
      .single();
    // join_code is only an internal database column now; it is never
    // returned to the app and viewers never need a code to watch.
    if (!error && data) return c.json({ id: data.id }, 201);
    if (error?.code !== '23505') break;
  }
  return c.json({ error: 'Could not save this live stream' }, 500);
});

streams.post('/:id/activate', async (c) => {
  const id = c.req.param('id');
  if (!uuid.test(id)) return c.json({ error: 'Live stream ID is required' }, 400);
  const admin = adminClient(c.env);
  const { data: before } = await admin
    .from('live_streams')
    .select('status')
    .eq('id', id)
    .eq('creator_id', c.var.user.id)
    .maybeSingle();
  const { data, error } = await admin
    .from('live_streams')
    .update({ status: 'live' })
    .eq('id', id)
    .eq('creator_id', c.var.user.id)
    .in('status', ['starting', 'live'])
    .select('id')
    .maybeSingle();
  if (error) throw error;
  if (!data) return c.json({ error: 'Live stream was not found' }, 404);
  // Notify followers once, when the stream first goes live.
  // Re-activating an already-live stream must not notify again;
  // the unique Inbox index also guards this.
  if (before?.status === 'starting') {
    try {
      await dispatchNotification(c.env, c.var.user.id, {
        type: 'live',
        live_id: id,
      });
    } catch {
      // The live itself must not fail because notification failed.
    }
  }
  return c.json({ live: true });
});

streams.post('/:id/end', async (c) => {
  const id = c.req.param('id');
  if (!uuid.test(id)) return c.json({ error: 'Live stream ID is required' }, 400);
  const admin = adminClient(c.env);
  const { data: stream, error: selectError } = await admin
    .from('live_streams')
    .select('status')
    .eq('id', id)
    .eq('creator_id', c.var.user.id)
    .maybeSingle();
  if (selectError) throw selectError;
  if (!stream) return c.json({ error: 'Live stream was not found' }, 404);

  if (stream.status === 'starting') {
    const { error } = await admin
      .from('live_streams')
      .delete()
      .eq('id', id)
      .eq('creator_id', c.var.user.id)
      .eq('status', 'starting');
    if (error) throw error;
  } else if (stream.status === 'live') {
    const { error } = await admin
      .from('live_streams')
      .update({ status: 'ended', ended_at: new Date().toISOString() })
      .eq('id', id)
      .eq('creator_id', c.var.user.id);
    if (error) throw error;
  }
  return c.json({ ended: true });
});

streams.get('/:id/signaling', async (c) => {
  if (c.req.header('Upgrade') !== 'websocket') {
    return c.json({ error: 'Expected a WebSocket connection' }, 426);
  }
  const id = c.req.param('id');
  const role = c.req.query('role');
  if (!uuid.test(id) || (role !== 'host' && role !== 'viewer')) {
    return c.json({ error: 'Invalid signaling request' }, 400);
  }
  const admin = adminClient(c.env);
  const { data: stream, error } = await admin
    .from('live_streams')
    .select('id, creator_id, status')
    .eq('id', id)
    .maybeSingle();
  if (error) throw error;
  if (!stream) return c.json({ error: 'Live stream was not found' }, 404);
  if (role === 'host' && stream.creator_id !== c.var.user.id) {
    return c.json({ error: 'Only the creator can host this stream' }, 403);
  }
  if (role === 'host' && stream.status === 'ended') {
    return c.json({ error: 'This live stream has ended' }, 409);
  }
  if (role === 'viewer' && stream.status !== 'live') {
    return c.json({ error: 'This live stream is not live yet' }, 409);
  }
  const room = c.env.LIVE_ROOM.get(c.env.LIVE_ROOM.idFromName(id));
  const headers = new Headers(c.req.raw.headers);
  headers.set('x-linkup-user-id', c.var.user.id);
  headers.set('x-linkup-ice', JSON.stringify(iceServers(c.env)));
  return room.fetch(new Request(c.req.raw.url, { headers }));
});
