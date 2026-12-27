import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:unity_ads_plugin/unity_ads_plugin.dart';
import 'package:vibely/config/unity_ads_config.dart';
import 'package:vibely/services/unity_ads_service.dart';

/// Unity banner ad. Used only on the Explore screen.
///
/// The banner view is created only after the Unity SDK has finished
/// initializing (creating it earlier fails the load permanently), the
/// 50px slot is always reserved (a zero-height platform view may never
/// load), and a failed load retries instead of hiding forever.
class UnityBannerWidget extends StatefulWidget {
  const UnityBannerWidget({super.key});

  @override
  State<UnityBannerWidget> createState() => _UnityBannerWidgetState();
}

class _UnityBannerWidgetState extends State<UnityBannerWidget> {
  Timer? _retryTimer;
  int _attempt = 0;

  @override
  void initState() {
    super.initState();
    UnityAdsService.instance.initialize();
  }

  @override
  void dispose() {
    _retryTimer?.cancel();
    super.dispose();
  }

  void _scheduleRetry() {
    _retryTimer?.cancel();
    _retryTimer = Timer(const Duration(seconds: 30), () {
      if (mounted) setState(() => _attempt++);
    });
  }

  @override
  Widget build(BuildContext context) {
    final placementId = UnityAdsConfig.androidBannerPlacementId;
    if (defaultTargetPlatform != TargetPlatform.android ||
        placementId.isEmpty) {
      return const SizedBox.shrink();
    }
    return Container(
      width: double.infinity,
      height: 50,
      alignment: Alignment.center,
      color: const Color(0xFF0B1120),
      child: ValueListenableBuilder<bool>(
        valueListenable: UnityAdsService.instance.initializedNotifier,
        builder: (context, initialized, _) {
          if (!initialized) return const SizedBox.shrink();
          return SizedBox(
            width: 320,
            height: 50,
            child: UnityBannerAd(
              key: ValueKey(_attempt),
              placementId: placementId,
              onLoad: (placementId) =>
                  debugPrint('Unity banner loaded: $placementId'),
              onClick: (placementId) =>
                  debugPrint('Unity banner clicked: $placementId'),
              onFailed: (placementId, error, message) {
                debugPrint(
                  'Unity banner failed for $placementId: $error: $message',
                );
                _scheduleRetry();
              },
            ),
          );
        },
      ),
    );
  }
}
