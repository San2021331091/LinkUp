import 'dart:async';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibely/screens/live_stream_screen.dart';
import 'package:vibely/screens/profile_screen.dart';
import 'package:vibely/screens/status_screen.dart';
import 'package:vibely/services/linkup_deep_link_service.dart';
import 'package:vibely/services/notification_inbox_service.dart';

class NotificationService {
  NotificationService._();

  static bool _initialized = false;
  static bool _notificationsEnabled = true;
  static String? _registeredUserId;
  static StreamSubscription<RemoteMessage>? _foregroundSubscription;
  static StreamSubscription<RemoteMessage>? _openedSubscription;
  static StreamSubscription<String>? _tokenSubscription;
  static StreamSubscription<AuthState>? _authSubscription;

  static Future<void> initialize() async {
    if (_initialized) return;

    final preferences = await SharedPreferences.getInstance();
    _notificationsEnabled =
        preferences.getBool('push_notifications_enabled') ?? true;

    if (defaultTargetPlatform == TargetPlatform.iOS) {
      await FirebaseMessaging.instance
          .setForegroundNotificationPresentationOptions(
            alert: true,
            badge: true,
            sound: true,
          );
    }
    _foregroundSubscription = FirebaseMessaging.onMessage.listen(
      _showForegroundPush,
    );
    _openedSubscription = FirebaseMessaging.onMessageOpenedApp.listen(
      _handleNotificationOpened,
    );
    _tokenSubscription = FirebaseMessaging.instance.onTokenRefresh.listen(
      (token) => _registerToken(token),
      onError: (Object error) => debugPrint('FCM token refresh failed: $error'),
    );

    final client = Supabase.instance.client;
    _authSubscription = client.auth.onAuthStateChange.listen((state) {
      final user = state.session?.user;
      if (user != null) {
        unawaited(_registerTokenForUser(user.id));
      }
    });

    final initialMessage = await FirebaseMessaging.instance.getInitialMessage();
    if (initialMessage != null) {
      _handleNotificationOpened(initialMessage);
    }

    _initialized = true;
  }

  static Future<void> _registerTokenForUser(String userId) async {
    if (!_notificationsEnabled) return;
    try {
      final settings = await FirebaseMessaging.instance.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );

      if (settings.authorizationStatus != AuthorizationStatus.authorized &&
          settings.authorizationStatus != AuthorizationStatus.provisional) {
        debugPrint('Notification permission was not granted.');
        return;
      }

      _registeredUserId = userId;
      final token = await FirebaseMessaging.instance.getToken();
      if (token != null && token.isNotEmpty) {
        await _registerToken(token);
      }
    } catch (e) {
      debugPrint('Could not register FCM token: $e');
    }
  }

  static Future<void> _registerToken(String token) async {
    if (!_notificationsEnabled) return;
    final userId =
        _registeredUserId ?? Supabase.instance.client.auth.currentUser?.id;
    if (userId == null || token.isEmpty) return;

    try {
      await Supabase.instance.client.rpc(
        'register_reel_notification_token',
        params: {'p_token': token},
      );
      _registeredUserId = userId;
    } catch (e) {
      debugPrint('Could not save FCM token: $e');
    }
  }

  static Future<void> setNotificationsEnabled(bool enabled) async {
    final previousValue = _notificationsEnabled;
    _notificationsEnabled = enabled;
    final preferences = await SharedPreferences.getInstance();
    await preferences.setBool('push_notifications_enabled', enabled);

    final client = Supabase.instance.client;
    try {
      if (!enabled) {
        await client.rpc(
          'set_reel_notifications_enabled',
          params: {'p_enabled': false},
        );
        _registeredUserId = null;
        return;
      }

      final userId = client.auth.currentUser?.id;
      if (userId != null) await _registerTokenForUser(userId);
    } catch (_) {
      _notificationsEnabled = previousValue;
      await preferences.setBool('push_notifications_enabled', previousValue);
      rethrow;
    }
  }

  static Future<void> unregisterCurrentDeviceToken() async {
    try {
      final client = Supabase.instance.client;
      final userId = _registeredUserId ?? client.auth.currentUser?.id;
      if (userId == null) return;

      final token = await FirebaseMessaging.instance.getToken();
      if (token != null && token.isNotEmpty) {
        await client.rpc(
          'unregister_reel_notification_token',
          params: {'p_token': token},
        );
      }
      _registeredUserId = null;
    } catch (e) {
      debugPrint('Could not remove FCM token: $e');
    }
  }

  static void _showForegroundPush(RemoteMessage message) {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    unawaited(NotificationInboxService.refreshUnread());
    Get.snackbar(
      message.notification?.title ?? 'LinkUp',
      message.notification?.body ?? 'You have a new notification.',
      snackPosition: SnackPosition.TOP,
      duration: const Duration(seconds: 5),
      onTap: (_) => _handleNotificationOpened(message),
    );
  }

  static void _handleNotificationOpened(RemoteMessage message) {
    final type = message.data['type']?.toString() ?? '';
    final videoId = message.data['video_id']?.toString() ?? '';
    final statusId = message.data['status_id']?.toString() ?? '';
    final liveId = message.data['live_id']?.toString() ?? '';
    final actorId = message.data['actor_id']?.toString() ?? '';
    if (type == 'status' || type == 'status_like') {
      unawaited(
        Get.to(
          () => StatusScreen(
            highlightStatusId: statusId.isEmpty ? null : statusId,
          ),
        ),
      );
      return;
    }
    if (type == 'live' && liveId.isNotEmpty) {
      unawaited(_openLive(liveId));
      return;
    }
    if (type == 'follow' && actorId.isNotEmpty) {
      unawaited(Get.to(() => ProfileScreen(userId: actorId)));
      return;
    }
    if (videoId.isEmpty) return;
    // New reel, like and comment: land on the exact post in For You,
    // same as a shared link. Never refresh to another video.
    unawaited(LinkUpDeepLinkService.openVideoById(videoId));
  }

  static Future<void> _openLive(String liveId) async {
    try {
      final row = await Supabase.instance.client
          .from('live_streams')
          .select()
          .eq('id', liveId)
          .maybeSingle();
      if (row == null || row['status'] != 'live') {
        Get.snackbar(
          'Live ended',
          'This live stream has ended.',
          snackPosition: SnackPosition.BOTTOM,
        );
        return;
      }
      await Get.to(
        () => LiveStreamViewerScreen(stream: Map<String, dynamic>.from(row)),
      );
    } catch (e) {
      debugPrint('Open live notification failed: $e');
    }
  }
}
