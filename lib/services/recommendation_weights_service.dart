import 'package:flutter/foundation.dart';
import 'package:vibely/services/linkup_api_service.dart';
import 'package:vibely/services/recommendation_service.dart';

/// Loads trained recommendation weights from the Hono API.
///
/// GitHub Actions trains the PyTorch model on real interactions and
/// publishes the weights to Supabase; `GET /v1/recommendation/weights`
/// serves them. Before the first successful training run (or if the
/// API is unreachable) this returns the hand-set starting weights, so
/// ranking never breaks while waiting for training data.
class RecommendationWeightsService {
  RecommendationWeightsService._();

  static RecommendationWeights _cached = RecommendationWeights.initial;
  static DateTime? _fetchedAt;
  static Future<RecommendationWeights>? _pending;

  static RecommendationWeights get cached => _cached;

  static Future<RecommendationWeights> load({
    bool forceRefresh = false,
  }) async {
    final fetchedAt = _fetchedAt;
    if (!forceRefresh &&
        fetchedAt != null &&
        DateTime.now().difference(fetchedAt) <
            const Duration(minutes: 30)) {
      return _cached;
    }
    final pending = _pending;
    if (pending != null) return pending;

    final request = _fetch();
    _pending = request;
    try {
      return await request;
    } finally {
      if (identical(_pending, request)) _pending = null;
    }
  }

  static Future<RecommendationWeights> _fetch() async {
    try {
      final json = await LinkUpApiService().get(
        '/v1/recommendation/weights',
        timeout: const Duration(seconds: 5),
      );
      _cached = RecommendationWeights.fromJson(json);
      _fetchedAt = DateTime.now();
    } catch (error) {
      // Feed ranking is best-effort: keep the last known weights.
      debugPrint('Recommendation weights unavailable: $error');
    }
    return _cached;
  }
}
