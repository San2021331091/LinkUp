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

async function isAuthenticated(request: Request): Promise<boolean> {
  const token = request.headers.get('Authorization')?.match(/^Bearer (.+)$/i)?.[1];
  const supabaseUrl = Deno.env.get('SUPABASE_URL');
  const publishableKey = Deno.env.get('SUPABASE_ANON_KEY') ??
    defaultKeyFromEnvironment('SUPABASE_PUBLISHABLE_KEYS');
  if (!token || !supabaseUrl || !publishableKey) return false;
  const client = createClient(supabaseUrl, publishableKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data, error } = await client.auth.getUser(token);
  return !error && data.user != null;
}

function providerMessage(data: unknown): string | null {
  if (typeof data !== 'object' || data === null) return null;
  const body = data as Record<string, unknown>;
  if (typeof body.message === 'string') return body.message;
  if (typeof body.error === 'string') return body.error;
  return null;
}

Deno.serve(async (request) => {
  if (request.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }
  if (request.method !== 'POST') {
    return jsonResponse({ error: 'Method not allowed' }, 405);
  }

  try {
    if (!await isAuthenticated(request)) {
      return jsonResponse({ error: 'Sign in to generate a video.' }, 401);
    }
    const apiKey = Deno.env.get('MAGICHOUR_API_KEY');
    if (!apiKey) {
      return jsonResponse({ error: 'Magic Hour video generation is not configured.' }, 503);
    }
    const body = await request.json().catch(() => null);
    if (!body || typeof body !== 'object') {
      return jsonResponse({ error: 'The video request is invalid.' }, 400);
    }

    if (body.action === 'create') {
      const prompt = typeof body.prompt === 'string' ? body.prompt.trim() : '';
      if (prompt.length < 5 || prompt.length > 2000) {
        return jsonResponse({ error: 'Describe the video in 5 to 2000 characters.' }, 400);
      }
      const response = await fetch('https://api.magichour.ai/v1/text-to-video', {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${apiKey}`,
          'Content-Type': 'application/json',
          'Idempotency-Key': crypto.randomUUID(),
        },
        body: JSON.stringify({
          end_seconds: 5,
          aspect_ratio: '16:9',
          model: 'ltx-2.5',
          resolution: '480p',
          audio: true,
          name: 'LinkUp AI video',
          style: { prompt },
        }),
        signal: AbortSignal.timeout(45_000),
      });
      const data = await response.json().catch(() => null);
      if (!response.ok) {
        console.error('Magic Hour video request failed with status', response.status);
        return jsonResponse({
          error: response.status === 402
            ? 'Magic Hour has no credits available for this video.'
            : providerMessage(data) ?? 'Magic Hour could not start this video.',
        }, response.status === 402 ? 402 : 502);
      }
      if (typeof data?.id !== 'string' || data.id.length === 0) {
        return jsonResponse({ error: 'Magic Hour did not return a video project ID.' }, 502);
      }
      return jsonResponse({
        id: data.id,
        status: 'queued',
        credits_charged: data.credits_charged,
      }, 201);
    }

    if (body.action === 'status') {
      const projectId = typeof body.project_id === 'string'
        ? body.project_id.trim()
        : '';
      if (!/^[a-zA-Z0-9_-]{1,128}$/.test(projectId)) {
        return jsonResponse({ error: 'The video project ID is invalid.' }, 400);
      }
      const response = await fetch(
        `https://api.magichour.ai/v1/video-projects/${encodeURIComponent(projectId)}`,
        {
          headers: { Authorization: `Bearer ${apiKey}` },
          signal: AbortSignal.timeout(30_000),
        },
      );
      const data = await response.json().catch(() => null);
      if (!response.ok) {
        console.error('Magic Hour status request failed with status', response.status);
        return jsonResponse({
          error: providerMessage(data) ?? 'Could not check Magic Hour video progress.',
        }, response.status === 404 ? 404 : 502);
      }
      const download = Array.isArray(data?.downloads) ? data.downloads[0] : null;
      const providerError = typeof data?.error === 'object' && data.error !== null
        ? (data.error as Record<string, unknown>).message
        : data?.error;
      return jsonResponse({
        id: data?.id,
        status: data?.status,
        video_url: typeof download?.url === 'string' ? download.url : null,
        error: typeof providerError === 'string' ? providerError : null,
      });
    }

    return jsonResponse({ error: 'Unknown video generation action.' }, 400);
  } catch (error) {
    console.error('LinkUp video generation request failed:', error);
    return jsonResponse({ error: 'Magic Hour video generation is temporarily unavailable.' }, 502);
  }
});
