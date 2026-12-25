import 'package:flutter_dotenv/flutter_dotenv.dart';

class UnityAdsConfig {
  static String get androidGameId => _get('UNITY_ADS_GAME_ID');
  static String get androidInterstitialPlacementId =>
      _get('UNITY_ADS_INTERSTITIAL_PLACEMENT_ID');
  static String get androidBannerPlacementId {
    final linkup = _get('UNITY_ADS_LINKUP_BANNER_PLACEMENT_ID');
    return linkup.isNotEmpty ? linkup : _get('UNITY_ADS_BANNER_PLACEMENT_ID');
  }

  static String get androidRewardedPlacementId =>
      _get('UNITY_ADS_REWARDED_PLACEMENT_ID');

  static String _get(String key) =>
      dotenv.isInitialized ? (dotenv.env[key]?.trim() ?? '') : '';
}
