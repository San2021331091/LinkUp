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
    const cloudflareAccountId = Deno.env.get('CLOUDFLARE_ACCOUNT_ID');
    const cloudflareApiToken = Deno.env.get('CLOUDFLARE_API_TOKEN');
    if (
      !supabaseUrl || !anonKey || !serviceRoleKey || !cloudflareAccountId ||
      !cloudflareApiToken
    ) {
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
    const id = body?.live_stream_id;
    if (typeof id !== 'string') {
      return jsonResponse({ error: 'Live stream ID is required' }, 400);
    }

    const admin = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: stream, error: selectError } = await admin
      .from('live_streams')
      .select('cloudflare_input_id, status')
      .eq('id', id)
      .eq('creator_id', user.id)
      .maybeSingle();
    if (selectError) throw selectError;
    if (!stream) {
      return jsonResponse({ error: 'Live stream was not found' }, 404);
    }

    if (stream.status !== 'ended') {
      const { error: updateError } = await admin
        .from('live_streams')
        .update({ status: 'ended', ended_at: new Date().toISOString() })
        .eq('id', id)
        .eq('creator_id', user.id);
      if (updateError) throw updateError;
    }

    const cloudflareUrl =
      `https://api.cloudflare.com/client/v4/accounts/${encodeURIComponent(cloudflareAccountId)}/stream/live_inputs/${encodeURIComponent(stream.cloudflare_input_id)}`;
    const cloudflareResponse = await fetch(cloudflareUrl, {
      method: 'DELETE',
      headers: { Authorization: `Bearer ${cloudflareApiToken}` },
    });
    if (!cloudflareResponse.ok && cloudflareResponse.status !== 404) {
      console.error('Cloudflare live input cleanup failed', cloudflareResponse.status);
      return jsonResponse({ error: 'Stream ended, but provider cleanup failed' }, 502);
    }

    return jsonResponse({ ended: true });
  } catch (error) {
    console.error('Live stream end failed:', error);
    return jsonResponse({ error: 'Could not end this live stream' }, 500);
  }
});
