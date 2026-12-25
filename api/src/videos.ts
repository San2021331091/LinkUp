import { Hono } from 'hono';
import { adminClient, canPost, trimmed, uuid, type Api } from './shared.ts';

// Replaces Supabase Edge Functions:
//   sign-cloudinary-upload -> POST /v1/videos/upload-signature
//   publish-video          -> POST /v1/videos
//   notify-new-reel        -> POST /v1/videos/:id/notify

export const videos = new Hono<Api>();

function toHex(bytes: ArrayBuffer): string {
  return [...new Uint8Array(bytes)]
    .map((byte) => byte.toString(16).padStart(2, '0'))
    .join('');
}

function isHttpsUrl(value: unknown): value is string {
  if (typeof value !== 'string' || value.length > 2048) return false;
  try {
    return new URL(value).protocol === 'https:';
  } catch {
    return false;
  }
}

videos.post('/upload-signature', async (c) => {
  const publicId = c.var.body.public_id;
  if (typeof publicId !== 'string' || !uuid.test(publicId)) {
    return c.json({ error: 'Upload ID is invalid' }, 400);
  }
  if (!(await canPost(c.var.db, c.var.user.id))) {
    return c.json({ error: 'This account cannot publish videos' }, 403);
  }
  const cloudinaryUrl = c.env.CLOUDINARY_URL;
  if (!cloudinaryUrl) {
    return c.json({ error: 'Uploads are not configured.' }, 503);
  }
  const cloudinary = new URL(cloudinaryUrl);
  if (cloudinary.protocol !== 'cloudinary:' || !cloudinary.hostname) {
    return c.json({ error: 'Uploads are not configured.' }, 503);
  }
  const apiKey = decodeURIComponent(cloudinary.username);
  const apiSecret = decodeURIComponent(cloudinary.password);
  if (!apiKey || !apiSecret) {
    return c.json({ error: 'Uploads are not configured.' }, 503);
  }
  const timestamp = Math.floor(Date.now() / 1000);
  const signature = toHex(
    await crypto.subtle.digest(
      'SHA-1',
      new TextEncoder().encode(
        `public_id=${publicId}&timestamp=${timestamp}${apiSecret}`,
      ),
    ),
  );
  return c.json({
    api_key: apiKey,
    cloud_name: cloudinary.hostname,
    public_id: publicId,
    timestamp,
    signature,
  });
});

videos.post('/', async (c) => {
  const body = c.var.body;
  const videoId = body.video_id;
  const title = trimmed(body.artist_song_name);
  const audioTrackName = trimmed(body.audio_track_name);
  const description = trimmed(body.description_tags);
  if (
    typeof videoId !== 'string' ||
    !uuid.test(videoId) ||
    title.length === 0 ||
    title.length > 160 ||
    audioTrackName.length > 240 ||
    description.length === 0 ||
    description.length > 5000 ||
    !isHttpsUrl(body.video_url) ||
    !isHttpsUrl(body.thumbnail_url)
  ) {
    return c.json({ error: 'Video details are invalid' }, 400);
  }
  if (!(await canPost(c.var.db, c.var.user.id))) {
    return c.json({ error: 'This account cannot publish videos' }, 403);
  }
  // User-scoped client: RLS still applies, same as the Edge Function.
  const { data, error } = await c.var.db
    .from('videos')
    .insert({
      id: videoId,
      user_id: c.var.user.id,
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
  if (error) throw error;
  return c.json({ video_id: data.id, published: true }, 201);
});

// ---- New-reel push notifications (was notify-new-reel) ----

const encoder = new TextEncoder();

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
  const result = (await response.json()) as { access_token?: unknown };
  if (!response.ok || typeof result.access_token !== 'string') {
    throw new Error(`FCM OAuth token request failed (${response.status})`);
  }
  return result.access_token;
}

videos.post('/:id/notify', async (c) => {
  const videoId = c.req.param('id');
  if (!uuid.test(videoId)) return c.json({ error: 'video_id is required' }, 400);
  if (!c.env.FIREBASE_SERVICE_ACCOUNT) {
    return c.json({ error: 'Notifications are not configured.' }, 503);
  }
  const admin = adminClient(c.env);
  const { data: video, error: videoError } = await admin
    .from('videos')
    .select('id, user_id, artist_song_name, description_tags')
    .eq('id', videoId)
    .eq('user_id', c.var.user.id)
    .maybeSingle();
  if (videoError) throw videoError;
  if (!video) return c.json({ error: 'Reel not found' }, 404);

  const [profileResult, tokenResult] = await Promise.all([
    admin.from('users').select('name').eq('uid', c.var.user.id).maybeSingle(),
    admin
      .from('reel_notification_tokens')
      .select('token')
      .eq('enabled', true)
      .neq('user_id', c.var.user.id),
  ]);
  if (tokenResult.error) throw tokenResult.error;
  const tokens = [...new Set((tokenResult.data ?? []).map((row) => row.token))];
  if (tokens.length === 0) return c.json({ sent: 0, failed: 0 });

  const serviceAccount = JSON.parse(c.env.FIREBASE_SERVICE_ACCOUNT);
  const projectId = serviceAccount.project_id;
  if (typeof projectId !== 'string' || !projectId) {
    return c.json({ error: 'Notifications are not configured.' }, 503);
  }
  const fcmToken = await getFcmAccessToken(serviceAccount);
  const creatorName = profileResult.data?.name?.trim() || 'Someone';
  const caption =
    video.artist_song_name?.trim() ||
    video.description_tags?.trim() ||
    'Tap to watch the new reel.';
  const title = `${creatorName} shared a new reel`;

  let sent = 0;
  let failed = 0;
  for (let index = 0; index < tokens.length; index += 100) {
    const batch = tokens.slice(index, index + 100);
    const outcomes = await Promise.all(
      batch.map(async (token) => {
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
                notification: { title, body: caption.slice(0, 180) },
                data: { type: 'new_reel', video_id: String(video.id) },
                android: {
                  priority: 'high',
                  notification: { channel_id: 'new_reels' },
                },
              },
            }),
          },
        );
        if (response.ok) return { sent: true, token, isUnregistered: false };
        let errorBody: { error?: { details?: Array<{ errorCode?: string }> } } = {};
        try {
          errorBody = await response.json();
        } catch {
          // Keep the failed count for non-JSON FCM responses.
        }
        return {
          sent: false,
          token,
          isUnregistered:
            errorBody.error?.details?.some(
              (detail) => detail.errorCode === 'UNREGISTERED',
            ) ?? false,
        };
      }),
    );
    sent += outcomes.filter((outcome) => outcome.sent).length;
    failed += outcomes.filter((outcome) => !outcome.sent).length;
    const expired = outcomes
      .filter((outcome) => !outcome.sent && outcome.isUnregistered)
      .map((outcome) => outcome.token);
    if (expired.length > 0) {
      await admin.from('reel_notification_tokens').delete().in('token', expired);
    }
  }
  return c.json({ sent, failed });
});
