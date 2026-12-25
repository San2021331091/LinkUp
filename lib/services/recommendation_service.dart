import 'dart:math' as math;

import 'package:vibely/models/video.dart';

/// For You recommendation ranking, TikTok/Reels style.
///
/// The score is a weighted sum of normalized features:
///   freshness        how new the video is (date) — strongest signal,
///                    so later uploads surface first
///   newVideoBoost    exploration boost for videos under 6 hours old,
///                    so brand-new posts get a chance to be seen
///   engagementRate   likes per view
///   commentRate      comments per view
///   popularity       log-scaled view count
///   following        creator is followed by the viewer
///   creatorAffinity  viewer liked this creator before
///   hashtagAffinity  viewer liked videos with these hashtags before
///   seenPenalty      viewer already watched it this session
///
/// The weights below are hand-set starting values, NOT trained results.
/// GitHub Actions runs `recommendation/train_from_supabase.py`
/// (PyTorch) on real logged interactions, publishes learned weights
/// to Supabase, and the Hono API serves them to the app. Until that
/// first successful training run, [RecommendationWeights.initial]
/// remains the fallback. PyTorch itself cannot run inside Cloudflare
/// Workers — training is scheduled, inference is this dot product.
class RecommendationWeights {
  final double freshness;
  final double newVideoBoost;
  final double engagementRate;
  final double commentRate;
  final double popularity;
  final double following;
  final double creatorAffinity;
  final double hashtagAffinity;
  final double seenPenalty;
  final double shareRate;
  final double skipRate;
  final double watchQuality;
  final double engagementVolume;
  final double bias;


  const RecommendationWeights({
    this.freshness = 3.0,
    this.newVideoBoost = 0.8,
    this.engagementRate = 2.0,
    this.commentRate = 1.2,
    this.popularity = 0.6,
    this.following = 0.7,
    this.creatorAffinity = 1.0,
    this.hashtagAffinity = 0.8,
    this.seenPenalty = -1.5,
    this.shareRate = 1.5,
    this.skipRate = -1.2,
    this.watchQuality = 1.0,
    this.engagementVolume = 0.5,
    this.bias = 0.0,
  });

  static const initial = RecommendationWeights();

  factory RecommendationWeights.fromJson(Map<String, dynamic> json) {
    // Hono returns {weights: {...}, bias: ...}; flat JSON is also
    // accepted so a committed model_weights.json can be read directly.
    final nested = json['weights'];
    final source = nested is Map
        ? Map<String, dynamic>.from(nested)
        : json;
    double read(String key, double fallback) {
      final value = source[key];
      if (value is! num || !value.isFinite) return fallback;
      return value.toDouble().clamp(-10.0, 10.0);
    }

    const d = RecommendationWeights.initial;
    final rawBias = json['bias'];
    return RecommendationWeights(
      freshness: read('freshness', d.freshness),
      newVideoBoost: read('new_video_boost', d.newVideoBoost),
      engagementRate: read('engagement_rate', d.engagementRate),
      commentRate: read('comment_rate', d.commentRate),
      popularity: read('popularity', d.popularity),
      following: read('following', d.following),
      creatorAffinity: read('creator_affinity', d.creatorAffinity),
      hashtagAffinity: read('hashtag_affinity', d.hashtagAffinity),
      seenPenalty: read('seen_penalty', d.seenPenalty),
      shareRate: read('share_rate', d.shareRate),
      skipRate: read('skip_rate', d.skipRate),
      watchQuality: read('watch_quality', d.watchQuality),
      engagementVolume: read('engagement_volume', d.engagementVolume), 
      bias: rawBias is num && rawBias.isFinite
          ? rawBias.toDouble().clamp(-10.0, 10.0)
          : d.bias,
    );
  }
}

class RecommendationService {
  final RecommendationWeights weights;

  const RecommendationService({this.weights = RecommendationWeights.initial});

  static Set<String> hashtagsOf(Video video) {
    final text = video.descriptionTags ?? '';
    return RegExp(r'#([\p{L}\p{N}_]+)', unicode: true)
        .allMatches(text)
        .map((match) => match.group(1)!.toLowerCase())
        .toSet();
  }

  /// Feature vector for one video. Keys match the PyTorch training
  /// script's feature names exactly.
  Map<String, double> features(
    Video video, {
    required DateTime now,
    Set<String> followingIds = const {},
    Map<String, int> likedCreatorCounts = const {},
    Map<String, int> likedHashtagCounts = const {},
    Set<String> seenVideoIds = const {},
  }) {
    final createdAt = video.createdAt;
    final ageHours = createdAt == null
        ? 24 * 30.0
        : math.max(0.0, now.difference(createdAt).inMinutes / 60.0);
    final views = math.max(0, video.viewsCount ?? 0);
    final likes = math.max(0, video.likesCount ?? 0);
    final comments = math.max(0, video.commentsCount ?? 0);
    final shares = math.max(0, video.sharesCount ?? 0);
    final skips = math.max(0, video.skipCount ?? 0);
    final avgWatch = math.max(0.0, video.avgWatchSeconds ?? 0); 
    // Smoothed rates so a video with 1 view and 1 like does not beat
    // a video with 10k views and 2k likes.
    final engagementRate = likes / (views + 20.0);
    final commentRate = comments / (views + 20.0);

    final creatorLikes = likedCreatorCounts[video.userId] ?? 0;
    final tags = hashtagsOf(video);
    var tagLikes = 0;
    for (final tag in tags) {
      tagLikes += likedHashtagCounts[tag] ?? 0;
    }

    return {
      // exp decay: 1.0 now, ~0.37 at 3 days, ~0.1 at a week.
      'freshness': math.exp(-ageHours / 72.0),
      'new_video_boost': ageHours < 6 ? 1.0 : 0.0,
      'engagement_rate': math.min(1.0, engagementRate * 5),
      'comment_rate': math.min(1.0, commentRate * 10),
      'popularity': math.min(1.0, math.log(views + 1) / math.log(100000)),
      'following': followingIds.contains(video.userId) ? 1.0 : 0.0,
      'creator_affinity': math.min(1.0, creatorLikes / 3.0),
      'hashtag_affinity': tags.isEmpty
          ? 0.0
          : math.min(1.0, tagLikes / (tags.length * 2.0)),
      'seen_penalty': seenVideoIds.contains(video.id) ? 1.0 : 0.0,
      // Shares per view: strongest viral signal.
      'share_rate': math.min(1.0, shares / (views + 20.0) * 10),
      // Fraction who skipped fast: negative signal (weight < 0).
      'skip_rate': math.min(1.0, skips / (views + 20.0)),
      // Average watch seconds, capped at 30s = full quality.
      'watch_quality': math.min(1.0, avgWatch / 30.0),
      // Total likes+comments+shares, log-scaled.
      'engagement_volume': math.min(
        1.0,
        math.log(likes + comments + shares + 1) / math.log(10000),
      ),
    };
  }

  double score(
    Video video, {
    required DateTime now,
    Set<String> followingIds = const {},
    Map<String, int> likedCreatorCounts = const {},
    Map<String, int> likedHashtagCounts = const {},
    Set<String> seenVideoIds = const {},
  }) {
    final f = features(
      video,
      now: now,
      followingIds: followingIds,
      likedCreatorCounts: likedCreatorCounts,
      likedHashtagCounts: likedHashtagCounts,
      seenVideoIds: seenVideoIds,
    );
    return weights.bias +
        weights.freshness * f['freshness']! +
        weights.newVideoBoost * f['new_video_boost']! +
        weights.engagementRate * f['engagement_rate']! +
        weights.commentRate * f['comment_rate']! +
        weights.popularity * f['popularity']! +
        weights.following * f['following']! +
        weights.creatorAffinity * f['creator_affinity']! +
        weights.hashtagAffinity * f['hashtag_affinity']! +
        weights.seenPenalty * f['seen_penalty']! +
        weights.shareRate * f['share_rate']! +
        weights.skipRate * f['skip_rate']! +
        weights.watchQuality * f['watch_quality']! +
        weights.engagementVolume * f['engagement_volume']!;
  }

  /// Returns a new list, best recommendation first. Ties break toward
  /// the newer video, so order is deterministic (no shuffle, no
  /// surprise reordering between refreshes).
  List<Video> rank(
    List<Video> videos, {
    DateTime? now,
    Set<String> followingIds = const {},
    Map<String, int> likedCreatorCounts = const {},
    Map<String, int> likedHashtagCounts = const {},
    Set<String> seenVideoIds = const {},
  }) {
    final at = now ?? DateTime.now();
    final scored = videos
        .map(
          (video) => (
            video: video,
            score: score(
              video,
              now: at,
              followingIds: followingIds,
              likedCreatorCounts: likedCreatorCounts,
              likedHashtagCounts: likedHashtagCounts,
              seenVideoIds: seenVideoIds,
            ),
          ),
        )
        .toList();
    scored.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      final aDate = a.video.createdAt;
      final bDate = b.video.createdAt;
      if (aDate == null && bDate == null) return 0;
      if (aDate == null) return 1;
      if (bDate == null) return -1;
      return bDate.compareTo(aDate);
    });
    return scored.map((entry) => entry.video).toList();
  }
}
