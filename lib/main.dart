import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:app_links/app_links.dart';
import 'package:vibely/controller/authentication_controller.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/app.dart';
import 'package:vibely/services/linkup_deep_link_service.dart';
import 'package:vibely/services/notification_service.dart';
import 'package:vibely/utils/friendly_error.dart';
import 'package:vibely/services/unity_ads_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:vibely/screens/reset_password_screen.dart';
import 'package:vibely/widgets/instertitial_widget.dart';
import 'package:vibely/widgets/rewarded_ad_widget.dart';

final AppLinks _appLinks = AppLinks();
bool _authNavigationReady = false;
bool _pendingPasswordRecovery = false;
bool _pendingOAuthSignIn = false;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Live TV player (mpv); must be initialized before any Player.
  MediaKit.ensureInitialized();
  FileDownloader().configureNotification(
    running: const TaskNotification(
      'Uploading video',
      'LinkUp is uploading your video ({progress})',
    ),
    complete: const TaskNotification(
      'Video transfer complete',
      'Return to LinkUp to finish publishing your video.',
    ),
    error: const TaskNotification(
      'Video upload failed',
      'Open LinkUp to try uploading again.',
    ),
    progressBar: true,
  );
  Get.put(AuthenticationController());

  try {
    await Firebase.initializeApp();
  } catch (e, stack) {
    debugPrint("Firebase initialization failed: $e");
    debugPrint(stack.toString());
  }

  try {
    await dotenv.load(fileName: "assets/.env");
    await SupabaseAuth.initialize();
  } catch (e, stack) {
    debugPrint("🔥 INIT ERROR: $e");
    debugPrint(stack.toString());
  }

  if (SupabaseAuth.maybeClient != null) {
    SupabaseAuth.supabase.auth.onAuthStateChange.listen(
      (state) async {
        if (state.event == AuthChangeEvent.passwordRecovery) {
          _pendingPasswordRecovery = true;
          if (_authNavigationReady) {
            Get.offAll(() => const ResetPasswordScreen());
            _pendingPasswordRecovery = false;
          }
          return;
        }

        if (state.event != AuthChangeEvent.signedIn ||
            state.session == null ||
            AuthenticationController.instanceAuth.handlingPasswordSignIn) {
          return;
        }
        final providers = state.session!.user.appMetadata['providers'];
        final provider = state.session!.user.appMetadata['provider'];
        const socialProviders = {'google', 'facebook'};
        if (socialProviders.contains(provider) ||
            (providers is List && providers.any(socialProviders.contains))) {
          if (_authNavigationReady) {
            await AuthenticationController.instanceAuth.completeOAuthSignIn();
          } else {
            _pendingOAuthSignIn = true;
          }
        }
      },
      onError: (Object error) {
        if (_authNavigationReady && Get.context != null) {
          Get.snackbar('Sign in failed', friendlyError(error));
        }
      },
    );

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
  unawaited(_initializeAds());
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

Future<void> _initializeAds() async {
  unawaited(UnityAdsService.instance.initialize());

  try {
    await MobileAds.instance.initialize();
    InterstitialAdWidget.loadAd();
    RewardedAdWidget.loadAd();
  } catch (error) {
    debugPrint('Google Mobile Ads initialization failed: $error');
  }
}

Future<void> _handleDeepLink(Uri uri) async {
  // Handles linkup://video/<id> (shared video -> For You) and
  // linkup://profile/<id>.
  await LinkUpDeepLinkService.handleUri(uri);
}
