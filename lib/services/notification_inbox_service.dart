import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    show PostgresChangeEvent, PostgresChangeFilter, PostgresChangeFilterType;
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/services/linkup_api_service.dart';

/// Notifications for everything: status posts, live starts, video
/// likes, comments, status likes and follows.
///
/// The Hono API verifies the event, inserts the Inbox row in
/// public.notifications (see supabase/notifications.sql, run once
/// in the Supabase SQL editor) and sends the FCM push. Every call
/// here is best-effort: the action itself never fails because a
/// notification could not be sent.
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

  /// Ask the API to create the Inbox notification and send the
  /// push. Types: like, comment, follow, status, status_like, live.
  /// Status and live go to all followers, so they need no
  /// [recipientId]. Never throws into the action flow.
  static Future<void> notify({
    String? recipientId,
    required String type,
    String? videoId,
    String? commentId,
    String? statusId,
    String? liveId,
  }) async {
    final uid = SupabaseAuth.currentUserId;
    if (uid.isEmpty) return;
    final recipient = recipientId?.trim() ?? '';
    if (recipient.isNotEmpty && recipient == uid) return;
    try {
      await LinkUpApiService().post('/v1/notifications/dispatch', {
        'type': type,
        if (recipient.isNotEmpty) 'recipient_id': recipient,
        if (videoId != null && videoId.isNotEmpty) 'video_id': videoId,
        if (commentId != null && commentId.isNotEmpty) 'comment_id': commentId,
        if (statusId != null && statusId.isNotEmpty) 'status_id': statusId,
        if (liveId != null && liveId.isNotEmpty) 'live_id': liveId,
      });
    } catch (_) {
      // API not deployed yet, duplicate, or offline: ignore.
    }
  }

  /// Unlike/unfollow removes the notification it created, so doing
  /// it again later notifies again.
  static Future<void> remove({
    required String? recipientId,
    required String type,
    String? videoId,
    String? statusId,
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
      if (statusId != null && statusId.isNotEmpty) {
        query = query.eq('status_id', statusId);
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
