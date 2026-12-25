import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/controller/video_feed_controller.dart';
import 'package:vibely/models/video.dart';
import 'package:vibely/screens/for_you_video_screen.dart';
import 'package:vibely/screens/profile_screen.dart';
import 'package:vibely/services/linkup_link_codec.dart';

/// LinkUp's own share links (the TikTok-style "relink").
///
/// A shared video never exposes its Cloudinary file URL. It shares a
/// LinkUp link instead:
///   linkup://video/<video-id>          (opens the app directly)
///   https://<web-host>/v/<video-id>    (when a web host is configured)
/// Opening either lands on the For You screen with that video post first.
/// Profiles work the same way with linkup://profile/<user-id> and /p/<id>.
class LinkUpDeepLinkService {
  static const pendingProfileUserIdKey = 'pending_profile_user_id';
  static const pendingVideoIdKey = 'pending_video_id';
  static bool _homeReady = false;
  static bool _openingLink = false;

  static void markHomeReady() => _homeReady = true;

  static void markHomeNotReady() => _homeReady = false;

  static Uri profileUri({required String userId, String? baseUrl}) =>
      LinkUpLinkCodec.profileUri(userId: userId, baseUrl: baseUrl);

  /// The link shared for a video post. Never the Cloudinary URL.
  static Uri videoUri({required String videoId, String? baseUrl}) =>
      LinkUpLinkCodec.videoUri(videoId: videoId, baseUrl: baseUrl);

  static String? profileUserIdFromUri(Uri uri) =>
      LinkUpLinkCodec.profileUserIdFromUri(uri);

  static String? videoIdFromUri(Uri uri) =>
      LinkUpLinkCodec.videoIdFromUri(uri);

  /// Entry point for every incoming link (app scheme or web).
  static Future<void> handleUri(Uri uri) async {
    final videoId = videoIdFromUri(uri);
    if (videoId != null) {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(pendingVideoIdKey, videoId);
      await openPendingLinks();
      return;
    }
    await handleProfileUri(uri);
  }

  static Future<void> handleProfileUri(Uri uri) async {
    var userId = profileUserIdFromUri(uri);
    if (userId != null && RegExp(r'^\d{5}$').hasMatch(userId)) {
      final row = await SupabaseAuth.supabase
          .from('users')
          .select('uid')
          .eq('referral_code', userId)
          .maybeSingle();
      if (row == null) return;
      userId = row['uid'] as String?;
    }
    if (userId == null) return;

    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(pendingProfileUserIdKey, userId);
    await openPendingLinks();
  }

  /// Opens a video post directly on the For You screen. Used by shared
  /// links and by new-reel notifications.
  static Future<void> openVideoById(String videoId) async {
    final cleanId = _cleanId(videoId);
    if (cleanId == null) return;
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(pendingVideoIdKey, cleanId);
    await openPendingLinks();
  }

  static Future<void> openPendingProfile() => openPendingLinks();

  static Future<void> openPendingLinks() async {
    if (_openingLink ||
        !_homeReady ||
        Get.context == null ||
        SupabaseAuth.maybeClient?.auth.currentUser == null) {
      return;
    }

    _openingLink = true;
    try {
      final preferences = await SharedPreferences.getInstance();

      final videoId = preferences.getString(pendingVideoIdKey);
      if (videoId != null && videoId.isNotEmpty) {
        await preferences.remove(pendingVideoIdKey);
        await _openVideo(videoId);
        return;
      }

      final userId = preferences.getString(pendingProfileUserIdKey);
      if (userId == null || userId.isEmpty) return;
      await preferences.remove(pendingProfileUserIdKey);
      Get.to(() => ProfileScreen(userId: userId));
    } finally {
      _openingLink = false;
    }
  }

  static Future<void> _openVideo(String videoId) async {
    try {
      final row = await SupabaseAuth.supabase
          .from('videos')
          .select()
          .eq('id', videoId)
          .maybeSingle();
      if (row == null) {
        Get.snackbar('Video unavailable', 'This video post no longer exists.');
        return;
      }
      final feed = Get.isRegistered<VideoFeedController>()
          ? Get.find<VideoFeedController>()
          : Get.put(VideoFeedController());
      feed.openVideoInForYou(Video.fromJson(Map<String, dynamic>.from(row)));
      Get.to(() => const ForYouVideoScreen());
    } catch (error) {
      debugPrint('Could not open shared video: $error');
      Get.snackbar('Video unavailable', 'Could not open this video post.');
    }
  }

  static String? _cleanId(String rawId) {
    final id = rawId.trim();
    if (id.isEmpty || id.length > 128) return null;
    return id;
  }
}
