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

function toHex(bytes: ArrayBuffer): string {
  return [...new Uint8Array(bytes)]
    .map((byte) => byte.toString(16).padStart(2, '0'))
    .join('');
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
    const cloudinaryUrl = Deno.env.get('CLOUDINARY_URL');
    if (!supabaseUrl || !anonKey || !cloudinaryUrl) {
      throw new Error('Required upload secrets are missing');
    }

    const authClient = createClient(supabaseUrl, anonKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const token = authorization.slice('Bearer '.length);
    const { data: { user }, error: authError } =
      await authClient.auth.getUser(token);
    if (authError || !user) {
      return jsonResponse({ error: 'Invalid session' }, 401);
    }

    const body = await request.json();
    const publicId = body?.public_id;
    if (
      typeof publicId !== 'string' ||
      !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i
        .test(publicId)
    ) {
      return jsonResponse({ error: 'Upload ID is invalid' }, 400);
    }

    const cloudinary = new URL(cloudinaryUrl);
    if (cloudinary.protocol !== 'cloudinary:' || !cloudinary.hostname) {
      throw new Error('CLOUDINARY_URL is invalid');
    }
    const [apiKey, apiSecret] = cloudinary.username
      ? [decodeURIComponent(cloudinary.username), decodeURIComponent(cloudinary.password)]
      : ['', ''];
    if (!apiKey || !apiSecret) throw new Error('Cloudinary credentials are invalid');

    const timestamp = Math.floor(Date.now() / 1000);
    const signingString = `public_id=${publicId}&timestamp=${timestamp}${apiSecret}`;
    const signature = toHex(
      await crypto.subtle.digest('SHA-1', new TextEncoder().encode(signingString)),
    );

    return jsonResponse({
      api_key: apiKey,
      cloud_name: cloudinary.hostname,
      public_id: publicId,
      timestamp,
      signature,
    });
  } catch (error) {
    console.error('Cloudinary upload signing failed:', error);
    return jsonResponse({ error: 'Could not prepare this upload' }, 500);
  }
});
