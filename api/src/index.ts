import { Hono } from 'hono';
import { bodyLimit } from 'hono/body-limit';
import { cors } from 'hono/cors';
import { HTTPException } from 'hono/http-exception';
import { adminClient, authenticate, uuid, type Api } from './shared.ts';
import { videos } from './videos.ts';
import { streams } from './streams.ts';
import { ai } from './ai.ts';
import { music } from './music.ts';
import { recommendation } from './recommendation.ts';
import { notifications } from './notifications.ts';
import { videoPreview } from './preview.ts';

export { LiveRoom } from './signaling.ts';

const app = new Hono<Api>();
app.use('*', cors({
  allowMethods: ['GET', 'POST', 'PATCH', 'DELETE', 'OPTIONS'],
  allowHeaders: ['Authorization', 'Content-Type'],
}));
app.get('/health', (c) => c.json({ status: 'ok' }));
// No AdMob SSV reward callback: rewarded ads are owner income only;
// users no longer earn coins for watching ads.
// Public share preview (Open Graph thumbnail for Facebook etc.).
// The Netlify share domain proxies /v/* to this route.
app.get('/v/:id', videoPreview);

const api = new Hono<Api>();
api.use('*', bodyLimit({
  maxSize: 1024 * 1024,
  onError: (c) => c.json({ error: 'Request body is too large' }, 413),
}));
api.use('*', authenticate);
api.use('*', async (c, next) => {
  if (c.req.method === 'POST' || c.req.method === 'PATCH') {
    const body = await c.req.json().catch(() => null);
    if (!body || typeof body !== 'object' || Array.isArray(body)) {
      return c.json({ error: 'Expected a JSON object' }, 400);
    }
    c.set('body', body as Record<string, unknown>);
  }
  await next();
});

api.route('/videos', videos);
api.route('/live-streams', streams);
api.route('/ai', ai);
api.route('/music', music);
api.route('/recommendation', recommendation);
api.route('/notifications', notifications);
api.delete('/admin/users/:id', async (c) => {
  const { user } = c.var;
  if (user.app_metadata?.role !== 'admin') {
    return c.json({ error: 'Administrator access is required' }, 403);
  }
  const id = c.req.param('id').toLowerCase();
  if (!uuid.test(id)) return c.json({ error: 'Invalid user ID' }, 400);
  if (id === user.id.toLowerCase()) {
    return c.json({ error: 'You cannot delete the active admin account.' }, 403);
  }
  const { error } = await adminClient(c.env).auth.admin.deleteUser(id);
  if (error?.status === 404) return c.json({ error: 'User not found' }, 404);
  if (error) throw error;
  return c.json({ deleted: true });
});

app.route('/v1', api);
app.notFound((c) => c.json({ error: 'Route not found' }, 404));
app.onError((err, c) => {
  if (err instanceof HTTPException) return c.json({ error: err.message }, err.status);
  // Don't log request headers, prompts, or upstream error bodies.
  console.error('LinkUp API request failed', c.req.method, err.name);
  return c.json({ error: 'The request could not be completed.' }, 500);
});

export default app;
