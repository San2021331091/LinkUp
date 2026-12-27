import { Hono } from 'hono';
import { adminClient, trimmed, uuid, type Api, type Bindings } from './shared.ts';

// One notification system for everything, not only new reels:
// status posts, live starts, video likes, comments and follows all
// create an Inbox row and send an FCM push to the recipient.
// The app calls POST /v1/notifications/dispatch after the action;
// the server verifies the event before notifying anyone.
export const notifications = new Hono<Api>();

type DispatchBody = Record<string, unknown>;
type PushData = Record<string, string>;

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

async function sendPushToUsers(
  env: Bindings,
  recipientIds: string[],
  title: string,
  body: string,
  data: PushData,
): Promise<{ sent: number; failed: number }> {
  if (recipientIds.length === 0 || !env.FIREBASE_SERVICE_ACCOUNT) {
    return { sent: 0, failed: 0 };
  }
  const admin = adminClient(env);
  const { data: tokenRows, error } = await admin
    .from('reel_notification_tokens')
    .select('token')
    .eq('enabled', true)
    .in('user_id', recipientIds);
  if (error) throw error;
  const tokens = [...new Set((tokenRows ?? []).map((row) => row.token))];
  if (tokens.length === 0) return { sent: 0, failed: 0 };

  const serviceAccount = JSON.parse(env.FIREBASE_SERVICE_ACCOUNT);
  const projectId = serviceAccount.project_id;
  if (typeof projectId !== 'string' || !projectId) return { sent: 0, failed: 0 };
  const fcmToken = await getFcmAccessToken(serviceAccount);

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
                notification: { title, body: body.slice(0, 180) },
                data,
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
  return { sent, failed };
}

async function followerIds(env: Bindings, actorId: string): Promise<string[]> {
  const admin = adminClient(env);
  // Followers are stored as users.following = [followed user ids].
  const { data, error } = await admin
    .from('users')
    .select('uid')
    .contains('following', [actorId])
    .neq('uid', actorId)
    .limit(500);
  if (error) throw error;
  return [...new Set((data ?? []).map((row) => String(row.uid)))];
}

async function actorName(env: Bindings, actorId: string): Promise<string> {
  const admin = adminClient(env);
  const { data } = await admin
    .from('users')
    .select('name')
    .eq('uid', actorId)
    .maybeSingle();
  return data?.name?.trim() || 'Someone';
}

// Insert Inbox rows; only recipients whose row was really inserted
// (not a duplicate like/follow/status/live) get the push.
async function createInboxAndPush(
  env: Bindings,
  actorId: string,
  recipientIds: string[],
  type: string,
  fields: {
    videoId?: string;
    statusId?: string;
    liveId?: string;
    commentText?: string;
  },
  title: string,
  body: string,
  data: PushData,
): Promise<{ inbox: number; sent: number; failed: number }> {
  const recipients = [...new Set(recipientIds)].filter((id) => id && id !== actorId);
  if (recipients.length === 0) return { inbox: 0, sent: 0, failed: 0 };
  const admin = adminClient(env);
  const inserted: string[] = [];
  await Promise.all(
    recipients.map(async (recipientId) => {
      const { error } = await admin.from('notifications').insert({
        user_id: recipientId,
        actor_id: actorId,
        type,
        video_id: fields.videoId ?? null,
        status_id: fields.statusId ?? null,
        live_id: fields.liveId ?? null,
        comment_text: fields.commentText?.slice(0, 200) ?? null,
      });
      if (!error) inserted.push(recipientId);
      // Duplicate (unique index) or table not migrated yet: no push
      // for a notification that was not created.
    }),
  );
  const push = await sendPushToUsers(env, inserted, title, body, data);
  return { inbox: inserted.length, ...push };
}

export async function dispatchNotification(
  env: Bindings,
  actorId: string,
  body: DispatchBody,
): Promise<{ inbox: number; sent: number; failed: number }> {
  const type = trimmed(body.type);
  const admin = adminClient(env);
  const name = await actorName(env, actorId);

  if (type === 'like' || type === 'comment') {
    const videoId = trimmed(body.video_id);
    if (!uuid.test(videoId)) throw new Error('video_id is required');
    const { data: video, error } = await admin
      .from('videos')
      .select('id, user_id, artist_song_name')
      .eq('id', videoId)
      .maybeSingle();
    if (error) throw error;
    if (!video) throw new Error('Video not found');
    let commentText = '';
    if (type === 'comment') {
      const commentId = trimmed(body.comment_id);
      if (!uuid.test(commentId)) throw new Error('comment_id is required');
      const { data: comment, error: commentError } = await admin
        .from('comments')
        .select('id, video_id, user_id, comment_text')
        .eq('id', commentId)
        .eq('video_id', videoId)
        .eq('user_id', actorId)
        .maybeSingle();
      if (commentError) throw commentError;
      if (!comment) throw new Error('Comment not found');
      commentText = String(comment.comment_text ?? '');
    }
    return createInboxAndPush(
      env,
      actorId,
      [String(video.user_id)],
      type,
      { videoId, commentText: commentText || undefined },
      type === 'like' ? `${name} liked your video` : `${name} commented on your video`,
      type === 'like'
        ? (video.artist_song_name?.trim() || 'Tap to watch your video.')
        : commentText,
      { type, video_id: videoId, actor_id: actorId },
    );
  }

  if (type === 'follow') {
    const recipientId = trimmed(body.recipient_id);
    if (!uuid.test(recipientId)) throw new Error('recipient_id is required');
    const { data: actor, error } = await admin
      .from('users')
      .select('following')
      .eq('uid', actorId)
      .maybeSingle();
    if (error) throw error;
    const following = Array.isArray(actor?.following) ? actor.following : [];
    if (!following.includes(recipientId)) throw new Error('Follow not found');
    return createInboxAndPush(
      env,
      actorId,
      [recipientId],
      type,
      {},
      `${name} started following you`,
      'Tap to see their profile.',
      { type, actor_id: actorId },
    );
  }

  if (type === 'status' || type === 'status_like') {
    const statusId = trimmed(body.status_id);
    if (!uuid.test(statusId)) throw new Error('status_id is required');
    const { data: status, error } = await admin
      .from('statuses')
      .select('id, user_id, content')
      .eq('id', statusId)
      .maybeSingle();
    if (error) throw error;
    if (!status) throw new Error('Status not found');
    const statusBody = String(status.content ?? '').trim() || 'Tap to see the status.';
    if (type === 'status') {
      if (String(status.user_id) !== actorId) throw new Error('Status not found');
      return createInboxAndPush(
        env,
        actorId,
        await followerIds(env, actorId),
        type,
        { statusId },
        `${name} posted a status`,
        statusBody,
        { type, status_id: statusId, actor_id: actorId },
      );
    }
    return createInboxAndPush(
      env,
      actorId,
      [String(status.user_id)],
      type,
      { statusId },
      `${name} liked your status`,
      statusBody,
      { type, status_id: statusId, actor_id: actorId },
    );
  }

  if (type === 'live') {
    const liveId = trimmed(body.live_id);
    if (!uuid.test(liveId)) throw new Error('live_id is required');
    const { data: stream, error } = await admin
      .from('live_streams')
      .select('id, creator_id, title, status')
      .eq('id', liveId)
      .eq('creator_id', actorId)
      .maybeSingle();
    if (error) throw error;
    if (!stream || stream.status !== 'live') throw new Error('Live stream not found');
    return createInboxAndPush(
      env,
      actorId,
      await followerIds(env, actorId),
      type,
      { liveId },
      `${name} is live now`,
      String(stream.title ?? '').trim() || 'Tap to watch the live stream.',
      { type, live_id: liveId, actor_id: actorId },
    );
  }

  throw new Error('Unknown notification type');
}

notifications.post('/dispatch', async (c) => {
  try {
    const result = await dispatchNotification(c.env, c.var.user.id, c.var.body);
    return c.json(result);
  } catch (error) {
    const message = error instanceof Error ? error.message : 'Notification failed';
    const known = [
      'video_id is required',
      'comment_id is required',
      'recipient_id is required',
      'status_id is required',
      'live_id is required',
      'Video not found',
      'Comment not found',
      'Follow not found',
      'Status not found',
      'Live stream not found',
      'Unknown notification type',
    ];
    if (known.includes(message)) return c.json({ error: message }, 400);
    throw error;
  }
});
