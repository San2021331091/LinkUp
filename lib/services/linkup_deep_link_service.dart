import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/screens/profile_screen.dart';

class LinkUpDeepLinkService {
  static const pendingProfileUserIdKey = 'pending_profile_user_id';
  static bool _homeReady = false;
  static bool _openingProfile = false;

  static void markHomeReady() => _homeReady = true;

  static void markHomeNotReady() => _homeReady = false;

  static Uri profileUri({required String userId, String? baseUrl}) {
    final cleanUserId = userId.trim();
    final rawBase = baseUrl?.trim() ?? '';
    final normalizedBase = rawBase.isEmpty
        ? null
        : Uri.tryParse(rawBase.contains('://') ? rawBase : 'https://$rawBase');

    if (normalizedBase != null &&
        normalizedBase.hasAuthority &&
        (normalizedBase.scheme == 'http' || normalizedBase.scheme == 'https')) {
      final path = normalizedBase.pathSegments
          .where((segment) => segment.isNotEmpty)
          .toList();
      return normalizedBase.replace(
        pathSegments: [...path, 'p', cleanUserId],
        query: null,
        fragment: null,
      );
    }

    return Uri(scheme: 'linkup', host: 'profile', pathSegments: [cleanUserId]);
  }

  static String? profileUserIdFromUri(Uri uri) {
    if (uri.scheme == 'linkup' && uri.host == 'profile') {
      return uri.pathSegments.isEmpty
          ? null
          : _cleanUserId(uri.pathSegments[0]);
    }

    if ((uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.pathSegments.length >= 2 &&
        (uri.pathSegments[0] == 'p' || uri.pathSegments[0] == 'profile')) {
      return _cleanUserId(uri.pathSegments[1]);
    }
    return null;
  }

  static Future<void> handleProfileUri(Uri uri) async {
    var userId = profileUserIdFromUri(uri);
    if (userId != null) {
      if (RegExp(r'^\d{5}$').hasMatch(userId)) {
        final row = await SupabaseAuth.supabase
            .from('users')
            .select('uid')
            .eq('referral_code', userId)
            .maybeSingle();
        if (row == null) return;
        userId = row['uid'] as String?;
      }
    }
    if (userId == null) return;

    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(pendingProfileUserIdKey, userId);
    await openPendingProfile();
  }

  static Future<void> openPendingProfile() async {
    if (_openingProfile ||
        !_homeReady ||
        Get.context == null ||
        SupabaseAuth.maybeClient?.auth.currentUser == null) {
      return;
    }

    _openingProfile = true;
    try {
      final preferences = await SharedPreferences.getInstance();
      final userId = preferences.getString(pendingProfileUserIdKey);
      if (userId == null || userId.isEmpty) return;

      await preferences.remove(pendingProfileUserIdKey);
      Get.to(() => ProfileScreen(userId: userId));
    } finally {
      _openingProfile = false;
    }
  }

  static String? _cleanUserId(String rawUserId) {
    final userId = rawUserId.trim();
    if (userId.isEmpty || userId.length > 128) return null;
    return userId;
  }
}
