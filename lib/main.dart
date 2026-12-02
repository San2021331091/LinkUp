import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:get/get.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:app_links/app_links.dart';
import 'package:vibely/controller/authentication_controller.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/app.dart';
import 'package:vibely/services/linkup_deep_link_service.dart';
import 'package:vibely/services/notification_service.dart';
import 'package:vibely/services/unity_ads_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:vibely/screens/reset_password_screen.dart';

final AppLinks _appLinks = AppLinks();
bool _authNavigationReady = false;
bool _pendingPasswordRecovery = false;
bool _pendingOAuthSignIn = false;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  try {
    await Firebase.initializeApp();
  } catch (e, stack) {
    debugPrint("Firebase initialization failed: $e");
    debugPrint(stack.toString());
  }

  try {
    await dotenv.load(fileName: ".env");

    await MobileAds.instance.initialize();

    Get.put(AuthenticationController());

    await SupabaseAuth.initialize();
  } catch (e, stack) {
    debugPrint("🔥 INIT ERROR: $e");
    debugPrint(stack.toString());
  }

  try {
    await UnityAdsService.instance.initialize();
  } catch (e, stack) {
    debugPrint("Unity Ads initialization failed: $e");
    debugPrint(stack.toString());
  }

  if (SupabaseAuth.maybeClient != null) {
    SupabaseAuth.supabase.auth.onAuthStateChange.listen((state) async {
      if (state.event == AuthChangeEvent.passwordRecovery) {
        _pendingPasswordRecovery = true;
        if (_authNavigationReady) {
          Get.offAll(() => const ResetPasswordScreen());
          _pendingPasswordRecovery = false;
        }
        return;
      }

      if (state.event != AuthChangeEvent.signedIn || state.session == null) {
        return;
      }
      final provider = state.session!.user.appMetadata['provider'];
      if (provider == 'google' || provider == 'facebook') {
        if (_authNavigationReady) {
          await AuthenticationController.instanceAuth.completeOAuthSignIn();
        } else {
          _pendingOAuthSignIn = true;
        }
      }
    });

    try {
      await NotificationService.initialize();
    } catch (e, stack) {
      debugPrint("Notification service initialization failed: $e");
      debugPrint(stack.toString());
    }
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
  WidgetsBinding.instance.addPostFrameCallback((_) async {
    _authNavigationReady = true;
    if (_pendingPasswordRecovery) {
      _pendingPasswordRecovery = false;
      Get.offAll(() => const ResetPasswordScreen());
    } else if (_pendingOAuthSignIn) {
      _pendingOAuthSignIn = false;
      await AuthenticationController.instanceAuth.completeOAuthSignIn();
    }
  });
}

Future<void> _handleDeepLink(Uri uri) async {
  debugPrint("🔗 Incoming deep link: $uri");

  await LinkUpDeepLinkService.handleProfileUri(uri);
}
