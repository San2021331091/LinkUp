import { createClient } from 'npm:@supabase/supabase-js@2';

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers':
    'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

const jsonResponse = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  });

function defaultKeyFromEnvironment(name: string): string | undefined {
  const value = Deno.env.get(name);
  if (!value) return undefined;
  try {
    const keys = JSON.parse(value);
    return typeof keys.default === 'string' ? keys.default : undefined;
  } catch {
    return undefined;
  }
}

Deno.serve(async (request) => {
  if (request.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }
  if (request.method !== 'POST') {
    return jsonResponse({ error: 'Method not allowed' }, 405);
  }

  const authorization = request.headers.get('Authorization');
  if (!authorization?.startsWith('Bearer ')) {
    return jsonResponse({ error: 'Authentication is required' }, 401);
  }

  try {
    const supabaseUrl = Deno.env.get('SUPABASE_URL');
    const anonKey = Deno.env.get('SUPABASE_ANON_KEY') ??
      defaultKeyFromEnvironment('SUPABASE_PUBLISHABLE_KEYS');
    const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ??
      defaultKeyFromEnvironment('SUPABASE_SECRET_KEYS');
    if (!supabaseUrl || !anonKey || !serviceRoleKey) {
      throw new Error('Required live-stream secrets are missing');
    }

    const token = authorization.slice('Bearer '.length);
    const authClient = createClient(supabaseUrl, anonKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: { user }, error: authError } =
      await authClient.auth.getUser(token);
    if (authError || !user) {
      return jsonResponse({ error: 'Invalid session' }, 401);
    }

    const body = await request.json();
    const title = typeof body?.title === 'string' ? body.title.trim() : '';
    if (!title || title.length > 100) {
      return jsonResponse({ error: 'A title of up to 100 characters is required' }, 400);
    }

    const admin = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: profile, error: profileError } = await admin
      .from('users')
      .select('is_banned')
      .eq('uid', user.id)
      .maybeSingle();
    if (profileError) throw profileError;
    if (!profile || profile.is_banned) {
      return jsonResponse({ error: 'This account cannot start a live stream' }, 403);
    }

    const { data: stream, error: insertError } = await admin
      .from('live_streams')
      .insert({
        creator_id: user.id,
        title,
        status: 'starting',
      })
      .select('id')
      .single();
    if (insertError) {
      console.error('Live stream database insert failed', insertError);
      return jsonResponse({ error: 'Could not save this live stream' }, 500);
    }

    return jsonResponse({ id: stream.id }, 201);
  } catch (error) {
    console.error('Live stream creation failed:', error);
    return jsonResponse({ error: 'Could not start a live stream' }, 500);
  }
});
