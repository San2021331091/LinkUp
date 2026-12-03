import { createClient } from 'npm:@supabase/supabase-js@2';

function publishableKey(): string | undefined {
  const legacyKey = Deno.env.get('SUPABASE_ANON_KEY');
  if (legacyKey) return legacyKey;
  const value = JSON.parse(Deno.env.get('SUPABASE_PUBLISHABLE_KEYS') ?? '{}');
  return typeof value.default === 'string' ? value.default : undefined;
}

Deno.serve(async (request) => {
  if (request.method !== 'POST') {
    return Response.json({ error: 'Method not allowed' }, { status: 405 });
  }
  const token = request.headers.get('Authorization')?.match(/^Bearer (.+)$/i)?.[1];
  if (!token) {
    return Response.json({ error: 'Sign in to generate an image.' }, { status: 401 });
  }

  try {
    const url = Deno.env.get('SUPABASE_URL');
    const key = publishableKey();
    const account = Deno.env.get('CLOUDFLARE_ACCOUNT_ID');
    const cloudflareKey = Deno.env.get('CLOUDFLARE_AI_API_TOKEN') ??
      Deno.env.get('CLOUDFLARE_API_TOKEN');
    if (!url || !key || !account || !cloudflareKey) {
      return Response.json({ error: 'Image generation is not configured.' }, { status: 503 });
    }

    const auth = createClient(url, key, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data, error } = await auth.auth.getUser(token);
    if (error || !data.user) {
      return Response.json({ error: 'Sign in to generate an image.' }, { status: 401 });
    }

    const body = await request.json().catch(() => null);
    const prompt = typeof body?.prompt === 'string' ? body.prompt.trim() : '';
    if (prompt.length < 1 || prompt.length > 2048) {
      return Response.json({ error: 'Enter an image prompt between 1 and 2048 characters.' }, { status: 400 });
    }

    const provider = await fetch(
      `https://api.cloudflare.com/client/v4/accounts/${encodeURIComponent(account)}/ai/run/@cf/black-forest-labs/flux-1-schnell`,
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${cloudflareKey}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ prompt }),
        signal: AbortSignal.timeout(90_000),
      },
    );
    if (!provider.ok) {
      console.error('Cloudflare image generation status:', provider.status);
      return Response.json({ error: 'Cloudflare could not generate the image.' }, { status: 502 });
    }
    const contentType = provider.headers.get('Content-Type') ?? '';
    return new Response(provider.body, {
      headers: {
        'Content-Type': contentType.startsWith('application/json')
          ? 'application/json'
          : 'application/octet-stream',
      },
    });
  } catch (error) {
    console.error('LinkUp image generation failed:', error);
    return Response.json({ error: 'Image generation is temporarily unavailable.' }, { status: 502 });
  }
});
