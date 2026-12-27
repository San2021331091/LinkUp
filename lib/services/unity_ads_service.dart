import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:unity_ads_plugin/unity_ads_plugin.dart';
import 'package:vibely/config/unity_ads_config.dart';

class UnityAdsService with WidgetsBindingObserver {
  UnityAdsService._();

  static final UnityAdsService instance = UnityAdsService._();

  static const _adInterval = Duration(minutes: 5);
  static const _rewardedInterval = Duration(minutes: 10);
  static const _retryInterval = Duration(seconds: 30);

  Timer? _scheduleTimer;
  Timer? _rewardedTimer;
  DateTime? _nextRewardedAt;
  Timer? _initializationRetryTimer;
  DateTime? _nextAdAt;
  bool _initializationStarted = false;
  bool _isInitialized = false;
  bool _isForeground = false;
  bool _isAdLoading = false;
  bool _isAdLoaded = false;
  bool _isAdShowing = false;
  bool _rewardedLoading = false;
  bool _rewardedLoaded = false;

  bool get isInitialized => _isInitialized;
  bool get rewardedReady => _rewardedLoaded;

  /// Banner widgets listen to this: a UnityBannerAd created before the
  /// SDK finishes initializing fails to load and never recovers.
  final ValueNotifier<bool> initializedNotifier = ValueNotifier(false);

  Future<void> initialize() async {
    if (defaultTargetPlatform != TargetPlatform.android ||
        _isInitialized ||
        _initializationStarted) {
      return;
    }

    final gameId = UnityAdsConfig.androidGameId;
    final placementId = UnityAdsConfig.androidInterstitialPlacementId;
    if (gameId.isEmpty || placementId.isEmpty) {
      debugPrint(
        'Unity Ads not initialized: UNITY_ADS_GAME_ID and '
        'UNITY_ADS_INTERSTITIAL_PLACEMENT_ID must be set in .env.',
      );
      return;
    }

    _initializationStarted = true;
    _isForeground =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    _initializationRetryTimer?.cancel();

    try {
      await UnityAds.init(
        gameId: gameId,
        testMode: kDebugMode,
        onComplete: _onInitialized,
        onFailed: (error, message) {
          _initializationStarted = false;
          debugPrint('Unity Ads initialization failed: $error: $message');
          _scheduleInitializationRetry();
        },
      );
    } catch (error, stackTrace) {
      _initializationStarted = false;
      debugPrint('Unity Ads initialization error: $error');
      debugPrintStack(stackTrace: stackTrace);
      _scheduleInitializationRetry();
    }
  }

  void _onInitialized() {
    _initializationStarted = false;
    _isInitialized = true;
    initializedNotifier.value = true;
    _nextAdAt = DateTime.now().add(_adInterval);
    _loadInterstitial();
    loadRewarded();
    _nextRewardedAt = DateTime.now().add(_rewardedInterval);
    _scheduleRewardedCheck();
    _scheduleNextCheck();
    debugPrint('Unity Ads initialized.');
  }

  void _scheduleInitializationRetry() {
    _initializationRetryTimer?.cancel();
    _initializationRetryTimer = Timer(_retryInterval, initialize);
  }

  void _loadInterstitial() {
    if (!_isInitialized || _isAdLoading || _isAdLoaded || _isAdShowing) {
      return;
    }

    _isAdLoading = true;
    UnityAds.load(
      placementId: UnityAdsConfig.androidInterstitialPlacementId,
      onComplete: (placementId) {
        _isAdLoading = false;
        _isAdLoaded = true;
        debugPrint('Unity interstitial loaded: $placementId');
        if (_isDue) _showInterstitial();
      },
      onFailed: (placementId, error, message) {
        _isAdLoading = false;
        debugPrint(
          'Unity interstitial load failed for $placementId: $error: $message',
        );
        _scheduleCheck(_retryInterval);
      },
    ).catchError((Object error, StackTrace stackTrace) {
      _isAdLoading = false;
      debugPrint('Unity interstitial load error: $error');
      debugPrintStack(stackTrace: stackTrace);
      _scheduleCheck(_retryInterval);
    });
  }

  bool get _isDue => _nextAdAt != null && !DateTime.now().isBefore(_nextAdAt!);

  void _scheduleNextCheck() {
    final nextAdAt = _nextAdAt;
    if (nextAdAt == null) return;

    final remaining = nextAdAt.difference(DateTime.now());
    _scheduleCheck(remaining.isNegative ? Duration.zero : remaining);
  }

  void _scheduleCheck(Duration delay) {
    _scheduleTimer?.cancel();
    if (!_isInitialized || !_isForeground || _isAdShowing) return;
    _scheduleTimer = Timer(delay, _checkIfDue);
  }

  void _checkIfDue() {
    if (!_isInitialized || !_isForeground || _isAdShowing) return;
    if (!_isDue) {
      _scheduleNextCheck();
      return;
    }

    if (_isAdLoaded) {
      _showInterstitial();
    } else {
      _loadInterstitial();
      _scheduleCheck(_retryInterval);
    }
  }

  Future<void> _showInterstitial() async {
    if (!_isInitialized || !_isForeground || !_isAdLoaded || _isAdShowing) {
      return;
    }

    _isAdLoaded = false;
    _isAdShowing = true;
    _nextAdAt = DateTime.now().add(_adInterval);

    try {
      await UnityAds.showVideoAd(
        placementId: UnityAdsConfig.androidInterstitialPlacementId,
        onStart: (placementId) =>
            debugPrint('Unity interstitial started: $placementId'),
        onClick: (placementId) =>
            debugPrint('Unity interstitial clicked: $placementId'),
        onComplete: (placementId) {
          debugPrint('Unity interstitial completed: $placementId');
          _finishInterstitial();
        },
        onSkipped: (placementId) {
          debugPrint('Unity interstitial skipped: $placementId');
          _finishInterstitial();
        },
        onFailed: (placementId, error, message) {
          debugPrint(
            'Unity interstitial show failed for $placementId: $error: $message',
          );
          _retryInterstitialAfterFailure();
        },
      );
    } catch (error, stackTrace) {
      debugPrint('Unity interstitial show error: $error');
      debugPrintStack(stackTrace: stackTrace);
      _retryInterstitialAfterFailure();
    }
  }

  void _finishInterstitial() {
    if (!_isAdShowing) return;
    _isAdShowing = false;
    _loadInterstitial();
    _scheduleNextCheck();
  }

  void _retryInterstitialAfterFailure() {
    _isAdShowing = false;
    _isAdLoaded = false;
    _nextAdAt = DateTime.now().add(_retryInterval);
    _loadInterstitial();
    _scheduleNextCheck();
  }

  bool get _rewardedDue =>
      _nextRewardedAt != null && !DateTime.now().isBefore(_nextRewardedAt!);

  void _scheduleRewardedCheck([Duration? delay]) {
    _rewardedTimer?.cancel();
    if (!_isInitialized || !_isForeground) return;
    final remaining =
        delay ??
        (_nextRewardedAt?.difference(DateTime.now()) ?? _rewardedInterval);
    _rewardedTimer = Timer(
      remaining.isNegative ? Duration.zero : remaining,
      _checkRewardedDue,
    );
  }

  void _checkRewardedDue() {
    if (!_isInitialized || !_isForeground) return;
    if (!_rewardedDue) {
      _scheduleRewardedCheck();
      return;
    }
    if (_isAdShowing) {
      _scheduleRewardedCheck(_retryInterval);
      return;
    }
    if (_rewardedLoaded) {
      _nextRewardedAt = DateTime.now().add(_rewardedInterval);
      showRewarded().then((_) => _scheduleRewardedCheck());
    } else {
      loadRewarded();
      _scheduleRewardedCheck(_retryInterval);
    }
  }

  void loadRewarded() {
    final placementId = UnityAdsConfig.androidRewardedPlacementId;
    if (!_isInitialized ||
        placementId.isEmpty ||
        _rewardedLoading ||
        _rewardedLoaded) {
      return;
    }
    _rewardedLoading = true;
    UnityAds.load(
      placementId: placementId,
      onComplete: (placementId) {
        _rewardedLoading = false;
        _rewardedLoaded = true;
        debugPrint('Unity rewarded loaded: $placementId');
      },
      onFailed: (placementId, error, message) {
        _rewardedLoading = false;
        debugPrint(
          'Unity rewarded load failed for $placementId: $error: $message',
        );
      },
    ).catchError((Object error) {
      _rewardedLoading = false;
      debugPrint('Unity rewarded load error: $error');
    });
  }

  /// Shows the Unity rewarded ad. [onReward] runs only when the
  /// user finishes the ad; skipping gives no reward.
  Future<bool> showRewarded({void Function()? onReward}) async {
    final placementId = UnityAdsConfig.androidRewardedPlacementId;
    if (!_isInitialized || placementId.isEmpty || !_rewardedLoaded) {
      loadRewarded();
      return false;
    }
    _rewardedLoaded = false;
    var rewarded = false;
    try {
      await UnityAds.showVideoAd(
        placementId: placementId,
        onStart: (placementId) =>
            debugPrint('Unity rewarded started: $placementId'),
        onClick: (placementId) =>
            debugPrint('Unity rewarded clicked: $placementId'),
        onComplete: (placementId) {
          rewarded = true;
          debugPrint('Unity rewarded completed: $placementId');
          onReward?.call();
          loadRewarded();
        },
        onSkipped: (placementId) {
          debugPrint('Unity rewarded skipped: $placementId');
          loadRewarded();
        },
        onFailed: (placementId, error, message) {
          debugPrint(
            'Unity rewarded show failed for $placementId: $error: $message',
          );
          loadRewarded();
        },
      );
    } catch (error) {
      debugPrint('Unity rewarded show error: $error');
      loadRewarded();
    }
    return rewarded;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _isForeground = state == AppLifecycleState.resumed;
    if (!_isForeground) {
      _scheduleTimer?.cancel();
      _rewardedTimer?.cancel();
      return;
    }
    _checkIfDue();
    _checkRewardedDue();
    _scheduleNextCheck();
  }
}
