import 'package:flutter_dotenv/flutter_dotenv.dart';

class AdMovEnv {
  static String _get(String key) =>
      dotenv.isInitialized ? (dotenv.env[key] ?? '') : '';

  static String get bannerId => _get('ADMOB_BANNER_ID');
  static String get interstitialId => _get('ADMOB_INTERSTITIAL_ID');
  static String get rewardedId => _get('ADMOB_REWARDED_ID');
  static String get appId => _get('ADMOB_APP_ID');
}
