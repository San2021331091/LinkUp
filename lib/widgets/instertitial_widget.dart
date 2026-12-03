import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:vibely/config/admov_env.dart';

class InterstitialAdWidget {
  static InterstitialAd? _interstitialAd;
  static bool _isLoading = false;

  static void loadAd() {
    if (_isLoading ||
        _interstitialAd != null ||
        AdMovEnv.interstitialId.isEmpty) {
      return;
    }

    _isLoading = true;
    InterstitialAd.load(
      adUnitId: AdMovEnv.interstitialId,
      request: const AdRequest(),
      adLoadCallback: InterstitialAdLoadCallback(
        onAdLoaded: (ad) {
          _isLoading = false;
          _interstitialAd = ad;
        },
        onAdFailedToLoad: (error) {
          _isLoading = false;
          debugPrint('Interstitial ad failed to load: $error');
        },
      ),
    );
  }

  static Future<void> showAd() async {
    final ad = _interstitialAd;
    if (ad == null) {
      loadAd();
      return;
    }

    _interstitialAd = null;
    final finished = Completer<void>();
    var hasFinished = false;

    void finish() {
      if (hasFinished) return;
      hasFinished = true;
      ad.dispose();
      loadAd();
      if (!finished.isCompleted) finished.complete();
    }

    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (_) => finish(),
      onAdFailedToShowFullScreenContent: (_, error) {
        debugPrint('Interstitial ad failed to show: $error');
        finish();
      },
    );

    try {
      await ad.show();
      await finished.future;
    } catch (error) {
      debugPrint('Interstitial ad show error: $error');
      finish();
    }
  }
}
