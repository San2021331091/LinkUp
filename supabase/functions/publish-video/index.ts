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

function isHttpsUrl(value: unknown): value is string {
  if (typeof value !== 'string' || value.length > 2048) return false;
  try {
    return new URL(value).protocol === 'https:';
  } catch {
    return false;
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
      throw new Error('Required Supabase secrets are missing');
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
    const videoId = body?.video_id;
    const title = typeof body?.artist_song_name === 'string'
      ? body.artist_song_name.trim()
      : '';
    const audioTrackName = typeof body?.audio_track_name === 'string'
      ? body.audio_track_name.trim()
      : '';
    const description = typeof body?.description_tags === 'string'
      ? body.description_tags.trim()
      : '';
    if (
      typeof videoId !== 'string' ||
      !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i
        .test(videoId) ||
      title.length === 0 || title.length > 160 ||
      audioTrackName.length > 240 ||
      description.length === 0 || description.length > 5000 ||
      !isHttpsUrl(body?.video_url) || !isHttpsUrl(body?.thumbnail_url)
    ) {
      return jsonResponse({ error: 'Video details are invalid' }, 400);
    }

    const admin = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const userClient = createClient(supabaseUrl, anonKey, {
      auth: { persistSession: false, autoRefreshToken: false },
      global: { headers: { Authorization: `Bearer ${token}` } },
    });
    const { data: profile, error: profileError } = await admin
      .from('users')
      .select('is_banned')
      .eq('uid', user.id)
      .maybeSingle();
    if (profileError) throw profileError;
    if (!profile || profile.is_banned) {
      return jsonResponse({ error: 'This account cannot publish videos' }, 403);
    }

    const { data: video, error: insertError } = await userClient
      .from('videos')
      .insert({
        id: videoId,
        user_id: user.id,
        artist_song_name: title,
        audio_track_name: audioTrackName || null,
        description_tags: description,
        video_url: body.video_url,
        thumbnail_url: body.thumbnail_url,
        likes_count: 0,
        comments_count: 0,
        views_count: 0,
      })
      .select('id')
      .single();
    if (insertError) throw insertError;

    return jsonResponse({ video_id: video.id, published: true }, 201);
  } catch (error) {
    console.error('Video publish failed:', error);
    return jsonResponse({ error: 'Could not publish this video' }, 500);
  }
});
