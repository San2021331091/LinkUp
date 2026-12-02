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

const encoder = new TextEncoder();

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

function base64UrlEncode(bytes: Uint8Array): string {
  let binary = '';
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replaceAll('+', '-').replaceAll('/', '_').replace(/=+$/, '');
}

function encodeJson(value: unknown): string {
  return base64UrlEncode(encoder.encode(JSON.stringify(value)));
}

async function getFcmAccessToken(serviceAccount: {
  client_email: string;
  private_key: string;
  token_uri?: string;
}): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  const unsignedToken = [
    encodeJson({ alg: 'RS256', typ: 'JWT' }),
    encodeJson({
      iss: serviceAccount.client_email,
      scope: 'https://www.googleapis.com/auth/firebase.messaging',
      aud: serviceAccount.token_uri ?? 'https://oauth2.googleapis.com/token',
      iat: now,
      exp: now + 3600,
    }),
  ].join('.');

  const pem = serviceAccount.private_key
    .replace('-----BEGIN PRIVATE KEY-----', '')
    .replace('-----END PRIVATE KEY-----', '')
    .replace(/\s/g, '');
  const privateKeyBytes = Uint8Array.from(atob(pem), (char) => char.charCodeAt(0));
  const privateKey = await crypto.subtle.importKey(
    'pkcs8',
    privateKeyBytes,
    { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' },
    false,
    ['sign'],
  );
  const signature = await crypto.subtle.sign(
    'RSASSA-PKCS1-v1_5',
    privateKey,
    encoder.encode(unsignedToken),
  );
  const assertion = `${unsignedToken}.${base64UrlEncode(new Uint8Array(signature))}`;

  const response = await fetch(
    serviceAccount.token_uri ?? 'https://oauth2.googleapis.com/token',
    {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({
        grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
        assertion,
      }),
    },
  );
  const result = await response.json();
  if (!response.ok || typeof result.access_token !== 'string') {
    throw new Error(`FCM OAuth token request failed (${response.status})`);
  }
  return result.access_token;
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
    const serviceAccountJson = Deno.env.get('FIREBASE_SERVICE_ACCOUNT');
    if (!supabaseUrl || !anonKey || !serviceRoleKey || !serviceAccountJson) {
      throw new Error('Required notification service secrets are missing');
    }

    const authClient = createClient(supabaseUrl, anonKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const accessToken = authorization.slice('Bearer '.length);
    const { data: { user }, error: authError } =
      await authClient.auth.getUser(accessToken);
    if (authError || !user) {
      return jsonResponse({ error: 'Invalid session' }, 401);
    }

    const body = await request.json();
    const videoId = body?.video_id;
    if (typeof videoId !== 'string' || videoId.length === 0) {
      return jsonResponse({ error: 'video_id is required' }, 400);
    }

    const admin = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: video, error: videoError } = await admin
      .from('videos')
      .select('id, user_id, artist_song_name, description_tags')
      .eq('id', videoId)
      .eq('user_id', user.id)
      .maybeSingle();
    if (videoError) throw videoError;
    if (!video) return jsonResponse({ error: 'Reel not found' }, 404);

    const [profileResult, tokenResult] = await Promise.all([
      admin.from('users').select('name').eq('uid', user.id).maybeSingle(),
      admin
        .from('reel_notification_tokens')
        .select('token')
        .eq('enabled', true)
        .neq('user_id', user.id),
    ]);
    if (tokenResult.error) throw tokenResult.error;

    const tokens = [...new Set((tokenResult.data ?? []).map((row) => row.token))];
    if (tokens.length === 0) return jsonResponse({ sent: 0, failed: 0 });

    const serviceAccount = JSON.parse(serviceAccountJson);
    const projectId = serviceAccount.project_id;
    if (typeof projectId !== 'string' || !projectId) {
      throw new Error('Firebase service account has no project_id');
    }
    const fcmToken = await getFcmAccessToken(serviceAccount);
    const creatorName = profileResult.data?.name?.trim() || 'Someone';
    const reelCaption =
      video.artist_song_name?.trim() || video.description_tags?.trim() ||
      'Tap to watch the new reel.';
    const title = `${creatorName} shared a new reel`;

    let sent = 0;
    let failed = 0;
    for (let index = 0; index < tokens.length; index += 100) {
      const batch = tokens.slice(index, index + 100);
      const outcomes = await Promise.all(batch.map(async (token) => {
        const response = await fetch(
          `https://fcm.googleapis.com/v1/projects/${projectId}/messages:send`,
          {
            method: 'POST',
            headers: {
              Authorization: `Bearer ${fcmToken}`,
              'Content-Type': 'application/json',
            },
            body: JSON.stringify({
              message: {
                token,
                notification: { title, body: reelCaption.slice(0, 180) },
                data: { type: 'new_reel', video_id: String(video.id) },
                android: {
                  priority: 'high',
                  notification: { channel_id: 'new_reels' },
                },
              },
            }),
          },
        );

        if (response.ok) return { sent: true, token };
        let errorBody: { error?: { details?: Array<{ errorCode?: string }> } } = {};
        try {
          errorBody = await response.json();
        } catch {
          // Keep the failed count even when FCM returns a non-JSON response.
        }
        const isUnregistered = errorBody.error?.details?.some(
          (detail) => detail.errorCode === 'UNREGISTERED',
        );
        return { sent: false, token, isUnregistered };
      }));

      sent += outcomes.filter((outcome) => outcome.sent).length;
      const expiredTokens = outcomes
        .filter((outcome) => !outcome.sent && outcome.isUnregistered)
        .map((outcome) => outcome.token);
      failed += outcomes.filter((outcome) => !outcome.sent).length;
      if (expiredTokens.length > 0) {
        await admin
          .from('reel_notification_tokens')
          .delete()
          .in('token', expiredTokens);
      }
    }

    return jsonResponse({ sent, failed });
  } catch (error) {
    console.error('New reel notification failed:', error);
    return jsonResponse({ error: 'Could not send reel notifications' }, 500);
  }
});
