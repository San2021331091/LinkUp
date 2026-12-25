import { createClient, type SupabaseClient, type User } from '@supabase/supabase-js';
import type { MiddlewareHandler } from 'hono';
import { HTTPException } from 'hono/http-exception';

export type Bindings = {
  SUPABASE_URL: string;
  SUPABASE_ANON_KEY: string;
  SUPABASE_SERVICE_ROLE_KEY?: string;
  CLOUDINARY_URL?: string;
  FIREBASE_SERVICE_ACCOUNT?: string;
  ADMOB_REWARDED_AD_UNIT_ID?: string;
  OPENROUTER_API_KEY?: string;
  OPENROUTER_MODEL?: string;
  TAVILY_API_KEY?: string;
  MAGICHOUR_API_KEY?: string;
  JAMENDO_CLIENT_ID?: string;
  PIXABAY_API_KEY?: string;
  NOVAI_API_KEY?: string;
  ICE_SERVERS_JSON?: string;
  AI: Ai;
  LIVE_ROOM: DurableObjectNamespace;
};

export type Api = {
  Bindings: Bindings;
  Variables: {
    user: User;
    db: SupabaseClient;
    body: Record<string, unknown>;
  };
};

const auth = { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false };

export const authenticate: MiddlewareHandler<Api> = async (c, next) => {
  const token = c.req.header('Authorization')?.match(/^Bearer (\S+)$/i)?.[1];
  if (!token) return c.json({ error: 'Authentication is required' }, 401);
  const { SUPABASE_URL, SUPABASE_ANON_KEY } = c.env;
  if (!SUPABASE_URL || !SUPABASE_ANON_KEY) {
    return c.json({ error: 'Authentication is not configured' }, 503);
  }

  // The same bearer token scopes PostgREST queries to the user's RLS policies.
  const db = createClient(SUPABASE_URL, SUPABASE_ANON_KEY, {
    auth,
    global: { headers: { Authorization: `Bearer ${token}` } },
  });
  const { data, error } = await db.auth.getUser(token);
  if (error && (!error.status || error.status >= 500)) {
    return c.json({ error: 'Authentication is temporarily unavailable' }, 503);
  }
  if (error || !data.user?.id) return c.json({ error: 'Invalid session' }, 401);
  c.set('user', data.user);
  c.set('db', db);
  await next();
};

export function adminClient(env: Bindings) {
  if (!env.SUPABASE_URL || !env.SUPABASE_SERVICE_ROLE_KEY) {
    throw new HTTPException(503, { message: 'This service is not configured.' });
  }
  return createClient(env.SUPABASE_URL, env.SUPABASE_SERVICE_ROLE_KEY, { auth });
}

export async function canPost(db: SupabaseClient, uid: string) {
  const { data, error } = await db.from('users').select('is_banned').eq('uid', uid).maybeSingle();
  if (error) throw error;
  return data && !data.is_banned;
}

export const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export function trimmed(value: unknown): string {
  return typeof value === 'string' ? value.trim() : '';
}
