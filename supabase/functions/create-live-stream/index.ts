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

    const cloudflareUrl =
      `https://api.cloudflare.com/client/v4/accounts/${encodeURIComponent(cloudflareAccountId)}/stream/live_inputs`;
    const cloudflareResponse = await fetch(cloudflareUrl, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${cloudflareApiToken}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        meta: { name: title },
        preferLowLatency: true,
        recording: { mode: 'off' },
      }),
    });
    const cloudflareBody = await cloudflareResponse.json();
    const input = cloudflareBody?.result;
    const publishUrl = input?.webRTC?.url;
    const playbackUrl = input?.webRTCPlayback?.url;
    const inputId = input?.uid;
    const providerErrors: string[] = Array.isArray(cloudflareBody?.errors)
      ? cloudflareBody.errors.map((entry: unknown) => {
        if (entry === null || typeof entry !== 'object') return '';
        const error = entry as Record<string, unknown>;
        const code = typeof error.code === 'number' || typeof error.code === 'string'
          ? String(error.code)
          : '';
        const message = typeof error.message === 'string'
          ? error.message.trim().slice(0, 300)
          : '';
        return [code, message].filter(Boolean).join(': ');
      }).filter((message: string) => message.length > 0)
      : [];
    if (
      !cloudflareResponse.ok || !cloudflareBody?.success ||
      typeof inputId !== 'string' || typeof publishUrl !== 'string' ||
      typeof playbackUrl !== 'string'
    ) {
      const details = providerErrors.length > 0
        ? providerErrors
        : [cloudflareResponse.ok && cloudflareBody?.success
          ? 'Cloudflare did not return the required WebRTC publish and playback URLs.'
          : `Cloudflare API returned HTTP ${cloudflareResponse.status} without error details.`];
      console.error('Cloudflare live input creation failed', {
        status: cloudflareResponse.status,
        errors: details,
      });
      return jsonResponse({
        error: 'Cloudflare could not create the live input',
        details,
      }, 502);
    }

    const { data: stream, error: insertError } = await admin
      .from('live_streams')
      .insert({
        creator_id: user.id,
        title,
        cloudflare_input_id: inputId,
        playback_url: playbackUrl,
        status: 'starting',
      })
      .select('id')
      .single();
    if (insertError) {
      console.error('Live stream database insert failed', insertError);
      await fetch(`${cloudflareUrl}/${encodeURIComponent(inputId)}`, {
        method: 'DELETE',
        headers: { Authorization: `Bearer ${cloudflareApiToken}` },
      }).catch(() => undefined);
      return jsonResponse({ error: 'Could not save this live stream' }, 500);
    }

    // The publishing URL is a credential. Return it only to the authenticated creator.
    return jsonResponse({
      id: stream.id,
      publish_url: publishUrl,
      playback_url: playbackUrl,
    }, 201);
  } catch (error) {
    console.error('Live stream creation failed:', error);
    return jsonResponse({ error: 'Could not start a live stream' }, 500);
  }
});
