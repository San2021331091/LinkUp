import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:unity_ads_plugin/unity_ads_plugin.dart';
import 'package:vibely/config/unity_ads_config.dart';
import 'package:vibely/services/unity_ads_service.dart';

/// Unity banner ad. Used only on the Explore screen.
/// Shows nothing until the ad loads, and nothing at all when the
/// placement ID is missing from .env.
class UnityBannerWidget extends StatefulWidget {
  const UnityBannerWidget({super.key});

  @override
  State<UnityBannerWidget> createState() => _UnityBannerWidgetState();
}

class _UnityBannerWidgetState extends State<UnityBannerWidget> {
  bool _loaded = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    UnityAdsService.instance.initialize();
  }

  @override
  Widget build(BuildContext context) {
    final placementId = UnityAdsConfig.androidBannerPlacementId;
    if (defaultTargetPlatform != TargetPlatform.android ||
        placementId.isEmpty ||
        _failed) {
      return const SizedBox.shrink();
    }
    return Container(
      width: double.infinity,
      height: _loaded ? 50 : 0,
      alignment: Alignment.center,
      color: const Color(0xFF0B1120),
      child: UnityBannerAd(
        placementId: placementId,
        onLoad: (placementId) {
          debugPrint('Unity banner loaded: $placementId');
          if (mounted) setState(() => _loaded = true);
        },
        onClick: (placementId) =>
            debugPrint('Unity banner clicked: $placementId'),
        onFailed: (placementId, error, message) {
          debugPrint(
            'Unity banner failed for $placementId: $error: $message',
          );
          if (mounted) setState(() => _failed = true);
        },
      ),
    );
  }
}
