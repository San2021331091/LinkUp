import 'package:flutter_dotenv/flutter_dotenv.dart';

class UnityAdsConfig {
  static String get androidGameId => _get('UNITY_ADS_GAME_ID');
  static String get androidInterstitialPlacementId =>
      _get('UNITY_ADS_INTERSTITIAL_PLACEMENT_ID');

  static String _get(String key) =>
      dotenv.isInitialized ? (dotenv.env[key]?.trim() ?? '') : '';
}
