import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:get/get.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:app_links/app_links.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibely/controller/authentication_controller.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/app.dart';

final AppLinks _appLinks = AppLinks();

const String referralCodeKey = 'referral_code';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  try {
    await dotenv.load(fileName: ".env");

    await MobileAds.instance.initialize();

    Get.put(AuthenticationController());

    await SupabaseAuth.initialize();
  } catch (e, stack) {
    debugPrint("🔥 INIT ERROR: $e");
    debugPrint(stack.toString());
  }

  // Handle the link that launched the app
  try {
    final initialUri = await _appLinks.getInitialLink();

    if (initialUri != null) {
      await _handleDeepLink(initialUri);
    }
  } catch (e) {
    debugPrint("❌ Initial deep link error: $e");
  }

  // Listen for links while the app is running
  _appLinks.uriLinkStream.listen(
    (Uri uri) async {
      await _handleDeepLink(uri);
    },
    onError: (error) {
      debugPrint("❌ Deep link error: $error");
    },
  );

  runApp(const MyApp());
}

Future<void> _handleDeepLink(Uri uri) async {
  debugPrint("🔗 Incoming deep link: $uri");

  if (uri.pathSegments.length >= 2 &&
      uri.pathSegments[0] == 'r') {
    
    final referralCode = uri.pathSegments[1].trim();

    if (referralCode.isEmpty) {
      return;
    }

    final prefs = await SharedPreferences.getInstance();

    await prefs.setString(referralCodeKey, referralCode);

    debugPrint("🎁 Referral code saved: $referralCode");
  }
}