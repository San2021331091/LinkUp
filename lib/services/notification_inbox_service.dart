import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    show PostgresChangeEvent, PostgresChangeFilter, PostgresChangeFilterType;
import 'package:vibely/authentication/supabase_auth.dart';

/// TikTok-style Notifications / Inbox.
///
/// Rows live in public.notifications (see supabase/notifications.sql,
/// run once in the Supabase SQL editor). Every write here is
/// best-effort: until that table exists, likes/comments/follows keep
/// working exactly as before and simply produce no notification.
class NotificationInboxService {
  NotificationInboxService._();

  /// Unread count for the bell badge on the feed.
  static final ValueNotifier<int> unreadCount = ValueNotifier<int>(0);

  static bool _listening = false;
  static String _listeningForUserId = '';

  /// Load the unread count and keep it live with realtime inserts
  /// addressed to the signed-in user.
  static void startListening() {
    final client = SupabaseAuth.maybeClient;
    final uid = SupabaseAuth.currentUserId;
    if (client == null || uid.isEmpty) return;
    unawaited(refreshUnread());
    if (_listening && _listeningForUserId == uid) return;
    _listening = true;
    _listeningForUserId = uid;
    try {
      client
          .channel('notifications-inbox-$uid')
          .onPostgresChanges(
            event: PostgresChangeEvent.insert,
            schema: 'public',
            table: 'notifications',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'user_id',
              value: uid,
            ),
            callback: (_) => unawaited(refreshUnread()),
          )
          .subscribe();
    } catch (e) {
      debugPrint('Notifications realtime failed: $e');
    }
  }

  static Future<void> refreshUnread() async {
    final client = SupabaseAuth.maybeClient;
    final uid = SupabaseAuth.currentUserId;
    if (client == null || uid.isEmpty) {
      unreadCount.value = 0;
      return;
    }
    try {
      final rows = await client
          .from('notifications')
          .select('id')
          .eq('user_id', uid)
          .eq('is_read', false)
          .limit(100);
      unreadCount.value = (rows as List).length;
    } catch (_) {
      // Table not created yet: no badge, no error shown.
      unreadCount.value = 0;
    }
  }

  /// Create a notification for [recipientId]. Never notifies
  /// yourself, never throws into the like/comment/follow flow.
  static Future<void> notify({
    required String? recipientId,
    required String type,
    String? videoId,
    String? commentText,
  }) async {
    final client = SupabaseAuth.maybeClient;
    final uid = SupabaseAuth.currentUserId;
    final recipient = recipientId?.trim() ?? '';
    if (client == null || uid.isEmpty || recipient.isEmpty) return;
    if (recipient == uid) return;
    try {
      await client.from('notifications').insert({
        'user_id': recipient,
        'actor_id': uid,
        'type': type,
        'video_id': (videoId == null || videoId.isEmpty) ? null : videoId,
        'comment_text': commentText == null
            ? null
            : (commentText.length > 200
                  ? commentText.substring(0, 200)
                  : commentText),
      });
    } catch (_) {
      // Duplicate like/follow, table missing, or offline: ignore.
    }
  }

  /// Unlike/unfollow removes the notification it created, so doing
  /// it again later notifies again.
  static Future<void> remove({
    required String? recipientId,
    required String type,
    String? videoId,
  }) async {
    final client = SupabaseAuth.maybeClient;
    final uid = SupabaseAuth.currentUserId;
    final recipient = recipientId?.trim() ?? '';
    if (client == null || uid.isEmpty || recipient.isEmpty) return;
    if (recipient == uid) return;
    try {
      var query = client
          .from('notifications')
          .delete()
          .eq('user_id', recipient)
          .eq('actor_id', uid)
          .eq('type', type);
      if (videoId != null && videoId.isNotEmpty) {
        query = query.eq('video_id', videoId);
      }
      await query;
    } catch (_) {
      // Best-effort, same as notify().
    }
  }

  static Future<void> markAllRead() async {
    final client = SupabaseAuth.maybeClient;
    final uid = SupabaseAuth.currentUserId;
    if (client == null || uid.isEmpty) return;
    try {
      await client
          .from('notifications')
          .update({'is_read': true})
          .eq('user_id', uid)
          .eq('is_read', false);
      unreadCount.value = 0;
    } catch (_) {
      // Inbox still shows; badge refreshes on next load.
    }
  }
}
