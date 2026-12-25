import 'package:flutter_test/flutter_test.dart';
import 'package:vibely/models/video.dart';
// Pure codec only: importing the deep-link service would pull the
// whole app (screens/GetX) into this unit test's compilation.
import 'package:vibely/services/linkup_link_codec.dart';
import 'package:vibely/services/recommendation_service.dart';

Video makeVideo({
  required String id,
  required DateTime createdAt,
  int views = 0,
  int likes = 0,
  int comments = 0,
  String userId = 'creator-1',
  String description = '',
}) {
  return Video(
    id: id,
    userId: userId,
    descriptionTags: description,
    viewsCount: views,
    likesCount: likes,
    commentsCount: comments,
    createdAt: createdAt,
  );
}

void main() {
  const service = RecommendationService();
  final now = DateTime(2026, 12, 24, 23, 0);

  test('newer video ranks before an older video with no engagement', () {
    final old = makeVideo(
      id: 'old',
      createdAt: now.subtract(const Duration(days: 10)),
    );
    final fresh = makeVideo(
      id: 'fresh',
      createdAt: now.subtract(const Duration(hours: 1)),
    );
    final ranked = service.rank([old, fresh], now: now);
    expect(ranked.first.id, 'fresh');
  });

  test('high engagement can lift a slightly older video', () {
    final freshNoEngagement = makeVideo(
      id: 'fresh',
      createdAt: now.subtract(const Duration(hours: 2)),
      views: 500,
    );
    final loved = makeVideo(
      id: 'loved',
      createdAt: now.subtract(const Duration(days: 1)),
      views: 1000,
      likes: 400,
      comments: 80,
    );
    final ranked = service.rank([freshNoEngagement, loved], now: now);
    expect(ranked.first.id, 'loved');
  });

  test('seen videos are pushed down', () {
    final a = makeVideo(id: 'a', createdAt: now);
    final b = makeVideo(
      id: 'b',
      createdAt: now.subtract(const Duration(hours: 3)),
    );
    final ranked = service.rank([a, b], now: now, seenVideoIds: {'a'});
    expect(ranked.first.id, 'b');
  });

  test('hashtag affinity boosts matching videos', () {
    final plain = makeVideo(id: 'plain', createdAt: now);
    final tagged = makeVideo(
      id: 'tagged',
      createdAt: now,
      description: 'my song #music #dance',
    );
    final ranked = service.rank(
      [plain, tagged],
      now: now,
      likedHashtagCounts: {'music': 4, 'dance': 2},
    );
    expect(ranked.first.id, 'tagged');
  });

  test('trained weights JSON from Hono is parsed with fallback', () {
    final weights = RecommendationWeights.fromJson({
      'weights': {'freshness': 1.25, 'seen_penalty': -2.5},
      'bias': 0.75,
      'trained': true,
    });
    expect(weights.freshness, 1.25);
    expect(weights.seenPenalty, -2.5);
    expect(weights.bias, 0.75);
    expect(weights.engagementRate, RecommendationWeights.initial.engagementRate);
  });

  test('shared video link is a LinkUp link, never a file URL', () {
    expect(
      LinkUpLinkCodec.videoUri(videoId: 'abc-123').toString(),
      'https://leafy-tulumba-d38c23.netlify.app/v/abc-123',
    );
    expect(
      LinkUpLinkCodec.videoUri(
        videoId: 'abc-123',
        baseUrl: 'https://linkup.example.com',
      ).toString(),
      'https://linkup.example.com/v/abc-123',
    );
    expect(
      LinkUpLinkCodec.videoIdFromUri(
        Uri.parse('linkup://video/abc-123'),
      ),
      'abc-123',
    );
    expect(
      LinkUpLinkCodec.videoIdFromUri(
        Uri.parse('https://linkup.example.com/v/abc-123'),
      ),
      'abc-123',
    );
  });
}
