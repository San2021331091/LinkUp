import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/controller/video_feed_controller.dart';
import 'package:vibely/models/video.dart';
import 'package:vibely/screens/for_you_video_screen.dart';
import 'package:vibely/screens/profile_screen.dart';
import 'package:vibely/services/linkup_link_codec.dart';

/// Opens video and profile links from the app scheme or the web.
/// Video links select the requested post in For You.
class LinkUpDeepLinkService {
  static const pendingProfileUserIdKey = 'pending_profile_user_id';
  static const pendingVideoIdKey = 'pending_video_id';
  static bool Function()? _showHomeFeed;
  static bool _openingLink = false;

  static void markHomeReady(bool Function() showFeed) =>
      _showHomeFeed = showFeed;

  static void markHomeNotReady() => _showHomeFeed = null;

  static Uri profileUri({required String userId, String? baseUrl}) =>
      LinkUpLinkCodec.profileUri(userId: userId, baseUrl: baseUrl);

  /// The link shared for a video post. Never the Cloudinary URL.
  static Uri videoUri({required String videoId, String? baseUrl}) =>
      LinkUpLinkCodec.videoUri(videoId: videoId, baseUrl: baseUrl);

  static String? profileUserIdFromUri(Uri uri) =>
      LinkUpLinkCodec.profileUserIdFromUri(uri);

  static String? videoIdFromUri(Uri uri) => LinkUpLinkCodec.videoIdFromUri(uri);

  /// Entry point for every incoming link (app scheme or web).
  static Future<void> handleUri(Uri uri) async {
    final videoId = videoIdFromUri(uri);
    if (videoId != null) {
      await openVideoById(videoId);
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
    // Latest link wins, whichever kind it is.
    await preferences.remove(pendingVideoIdKey);
    await preferences.setString(pendingProfileUserIdKey, userId);
    await openPendingLinks();
  }

  /// Opens a video post directly on the For You screen. Used by shared
  /// links and by new-reel notifications.
  static Future<void> openVideoById(String videoId) async {
    final cleanId = _cleanId(videoId);
    if (cleanId == null) return;
    final preferences = await SharedPreferences.getInstance();
    await preferences.remove(pendingProfileUserIdKey);
    await preferences.setString(pendingVideoIdKey, cleanId);
    await openPendingLinks();
  }

  static Future<void> openPendingProfile() => openPendingLinks();

  static Future<void> openPendingLinks() async {
    if (_openingLink ||
        _showHomeFeed == null ||
        Get.context == null ||
        SupabaseAuth.maybeClient?.auth.currentUser == null) {
      return;
    }

    _openingLink = true;
    SharedPreferences? preferences;
    try {
      preferences = await SharedPreferences.getInstance();
      final prefs = preferences;

      // Another link can arrive during the database lookup or while a
      // profile is opening. Drain it before returning and never
      // navigate to a superseded result or leave it pending until the
      // next app start.
      while (_showHomeFeed != null) {
        final videoId = prefs.getString(pendingVideoIdKey);
        if (videoId != null && videoId.isNotEmpty) {
          await prefs.remove(pendingVideoIdKey);
          await _openVideo(videoId, prefs);
          continue;
        }
        final userId = prefs.getString(pendingProfileUserIdKey);
        if (userId == null || userId.isEmpty) break;
        await prefs.remove(pendingProfileUserIdKey);
        Get.to(() => ProfileScreen(userId: userId));
      }
    } finally {
      _openingLink = false;
      // A link that arrived after the loop's last check called
      // openPendingLinks while _openingLink was still true and was
      // turned away; drain it now.
      if (_showHomeFeed != null &&
          preferences != null &&
          (preferences.containsKey(pendingVideoIdKey) ||
              preferences.containsKey(pendingProfileUserIdKey))) {
        Future.microtask(openPendingLinks);
      }
    }
  }

  static Future<void> _openVideo(
    String videoId,
    SharedPreferences preferences,
  ) async {
    try {
      final row = await SupabaseAuth.supabase
          .from('videos')
          .select()
          .eq('id', videoId)
          .maybeSingle();
      if (preferences.containsKey(pendingVideoIdKey) ||
          preferences.containsKey(pendingProfileUserIdKey)) {
        return;
      }
      if (_showHomeFeed == null) {
        await preferences.setString(pendingVideoIdKey, videoId);
        return;
      }
      if (row == null) {
        Get.snackbar('Video unavailable', 'This video post no longer exists.');
        return;
      }
      final feed = Get.isRegistered<VideoFeedController>()
          ? Get.find<VideoFeedController>()
          : Get.put(VideoFeedController());
      feed.openVideoInForYou(Video.fromJson(Map<String, dynamic>.from(row)));
      if (_showHomeFeed?.call() != true) {
        Get.to(() => const ForYouVideoScreen());
      }
    } catch (error) {
      if (preferences.containsKey(pendingVideoIdKey) ||
          preferences.containsKey(pendingProfileUserIdKey)) {
        return;
      }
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
