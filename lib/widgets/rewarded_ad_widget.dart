import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/config/admov_env.dart';

class RewardedAdWidget {
  static RewardedAd? _rewardedAd;
  static bool _isLoading = false;
  static final ValueNotifier<bool> isReady = ValueNotifier(false);

  static void loadAd() {
    final userId = SupabaseAuth.currentUserId;
    if (_isLoading ||
        _rewardedAd != null ||
        userId.isEmpty ||
        AdMovEnv.rewardedId.isEmpty) {
      return;
    }
    _isLoading = true;

    RewardedAd.load(
      adUnitId: AdMovEnv.rewardedId,
      request: const AdRequest(),
      rewardedAdLoadCallback: RewardedAdLoadCallback(
        onAdLoaded: (ad) async {
          try {
            await ad.setServerSideOptions(
              ServerSideVerificationOptions(userId: userId),
            );
            _rewardedAd = ad;
            isReady.value = true;
          } catch (error) {
            ad.dispose();
            debugPrint('Could not set AdMob reward verification: $error');
          } finally {
            _isLoading = false;
          }
        },
        onAdFailedToLoad: (error) {
          _isLoading = false;
          isReady.value = false;
          debugPrint('Rewarded ad failed to load: $error');
        },
      ),
    );
  }

  static void showAd(
    void Function() onReward, {
    VoidCallback? onClosed,
  }) {
    final ad = _rewardedAd;
    if (ad == null) {
      Get.snackbar('Ad is loading', 'Please try again in a moment.');
      loadAd();
      return;
    }

    unawaited(
      showAdAndWait(onReward).then((_) {
        onClosed?.call();
      }),
    );
  }

  static Future<void> showAdAndWait(void Function() onReward) async {
    final ad = _rewardedAd;
    if (ad == null) {
      loadAd();
      return;
    }

    _rewardedAd = null;
    isReady.value = false;
    var wasClosed = false;
    final closed = Completer<void>();
    void closeAd() {
      if (wasClosed) return;
      wasClosed = true;
      ad.dispose();
      loadAd();
      if (!closed.isCompleted) closed.complete();
    }

    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (_) => closeAd(),
      onAdFailedToShowFullScreenContent: (_, error) {
        debugPrint('Rewarded ad failed to show: $error');
        closeAd();
      },
    );

    try {
      await ad.show(
        onUserEarnedReward: (_, reward) {
          debugPrint('AdMob reward callback: ${reward.amount} ${reward.type}');
          onReward();
        },
      );
      await closed.future;
    } catch (error) {
      debugPrint('Rewarded ad show error: $error');
      closeAd();
    }
  }
}
