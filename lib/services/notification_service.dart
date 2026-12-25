import 'dart:async';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibely/services/linkup_deep_link_service.dart';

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
    if (message.data['type'] != 'new_reel' ||
        defaultTargetPlatform != TargetPlatform.android) {
      return;
    }

    Get.snackbar(
      message.notification?.title ?? 'New reel',
      message.notification?.body ?? 'Someone shared a new reel.',
      snackPosition: SnackPosition.TOP,
      duration: const Duration(seconds: 5),
      onTap: (_) => _handleNotificationOpened(message),
    );
  }

  static void _handleNotificationOpened(RemoteMessage message) {
    final videoId = message.data['video_id']?.toString() ?? '';
    if (videoId.isEmpty) return;
    // Same as a shared link: land on the post in the For You screen.
    unawaited(LinkUpDeepLinkService.openVideoById(videoId));
  }
}
