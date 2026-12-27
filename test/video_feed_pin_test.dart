import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:vibely/controller/video_feed_controller.dart';
import 'package:vibely/models/video.dart';

Video _video(String id) => Video(id: id, userId: 'u1', videoUrl: '');

void main() {
  group('For You loading and refresh', () {
    setUp(() => Get.testMode = true);
    tearDown(() => Get.reset());

    test(
      'quick refresh cycles through the whole pool even without counted views',
      () async {
        final feed = Get.put(
          VideoFeedController(
            autoFetch: false,
            loadVideos: () async =>
                ['a', 'b', 'c', 'd', 'a'].map(_video).toList(),
          ),
        );
        await feed.fetchVideos();
        final order = [feed.videos.first.id];
        for (var i = 0; i < 7; i++) {
          await feed.fetchVideos(manualRefresh: true);
          expect(feed.videos.length, 4);
          order.add(feed.videos.first.id);
        }
        expect(order.take(4).toSet(), {'a', 'b', 'c', 'd'});
        expect(order.skip(4), order.take(4));
        expect(feed.viewedVideos, isEmpty);
      },
    );

    test(
      'newest link wins against a late upload response and an earlier link',
      () async {
        final query = Completer<List<Video>>();
        final feed = Get.put(
          VideoFeedController(autoFetch: false, loadVideos: () => query.future),
        );
        final fetching = feed.fetchVideos(
          forceRefresh: true,
          prioritizeVideoId: 'upload',
        );
        feed.openVideoInForYou(_video('first-link'));
        feed.openVideoInForYou(_video('second-link'));
        query.complete([_video('upload'), _video('first-link')]);
        await fetching;
        expect(feed.videos.first.id, 'second-link');
        expect(feed.pinnedForYouVideoId, 'second-link');
        expect(feed.forYouPageIndex.value, 0);
        await feed.fetchVideos(manualRefresh: true);
        expect(feed.pinnedForYouVideoId, isNull);
        expect(feed.videos.first.id, 'upload');
      },
    );

    test(
      'stale refresh cannot replace a new selection or lose pending inserts',
      () async {
        final delayed = Completer<List<Video>>();
        var count = 0;
        final feed = Get.put(
          VideoFeedController(
            autoFetch: false,
            loadVideos: () async {
              if (++count == 2) return delayed.future;
              return [_video('a'), _video('b')];
            },
          ),
        );
        await feed.fetchVideos();
        final refresh = feed.fetchVideos(manualRefresh: true);
        feed.openVideoInForYou(_video('linked'));
        feed.handleVideoInsert({'id': 'new'});
        delayed.complete([_video('b'), _video('a')]);
        await refresh;
        expect(feed.videos.first.id, 'linked');
        expect(feed.pendingNewVideoCount.value, 1);
      },
    );

    test(
      'refresh failure keeps the linked video and the pending badge',
      () async {
        final feed = Get.put(
          VideoFeedController(
            autoFetch: false,
            loadVideos: () async => throw StateError('offline'),
          ),
        );
        feed.openVideoInForYou(_video('linked'));
        feed.handleVideoInsert({'id': 'new'});
        await feed.fetchVideos(manualRefresh: true);
        expect(feed.pinnedForYouVideoId, 'linked');
        expect(feed.pendingNewVideoCount.value, 1);
        expect(feed.forYouError.value, isNotNull);
      },
    );

    test('completed refresh clears a stale pending badge', () async {
      final feed = Get.put(
        VideoFeedController(
          autoFetch: false,
          loadVideos: () async => [_video('a')],
        ),
      );
      await feed.fetchVideos();
      feed.handleVideoInsert({'id': 'deleted-before-refresh'});
      expect(feed.pendingNewVideoCount.value, 1);
      await feed.fetchVideos(manualRefresh: true);
      expect(feed.pendingNewVideoCount.value, 0);
    });
  });

  group('prioritizeVideo (shared-link refresh fix)', () {
    test('linked video moves ahead of the last uploaded video', () {
      // Feed as a refresh returns it: newest upload first.
      final feed = [_video('last-uploaded'), _video('linked'), _video('old')];

      final result = VideoFeedController.prioritizeVideo(feed, 'linked');

      expect(result.map((v) => v.id), ['linked', 'last-uploaded', 'old']);
    });

    test('pinned linked video is re-inserted if refresh list lacks it', () {
      final feed = [_video('last-uploaded'), _video('old')];

      final result = VideoFeedController.prioritizeVideo(
        feed,
        'linked',
        pinnedVideo: _video('linked'),
      );

      expect(result.first.id, 'linked');
      expect(result.length, 3);
    });

    test('no priority leaves newest-first order untouched', () {
      final feed = [_video('last-uploaded'), _video('old')];

      final result = VideoFeedController.prioritizeVideo(feed, null);

      expect(result.map((v) => v.id), ['last-uploaded', 'old']);
    });
  });

  group('pinned shared-link video', () {
    late VideoFeedController controller;

    setUp(() {
      Get.testMode = true;
      controller = Get.put(VideoFeedController(autoFetch: false));
      controller.forYouVideos.assignAll([
        _video('last-uploaded'),
        _video('old'),
      ]);
    });

    tearDown(() => Get.reset());

    test('opening a linked video pins it at the front', () {
      controller.openVideoInForYou(_video('linked'));

      expect(controller.forYouVideos.first.id, 'linked');
      expect(controller.pinnedForYouVideoId, 'linked');
      expect(controller.forYouPageIndex.value, 0);
    });

    test('scrolling away releases the pin for normal refresh', () {
      controller.openVideoInForYou(_video('linked'));

      controller.onForYouPageChanged(1);

      expect(controller.pinnedForYouVideoId, isNull);
      expect(controller.forYouPageIndex.value, 1);
    });
  });

  group('rotateForRefresh (manual refresh must change the front)', () {
    test('pending new videos first, then unseen, seen last', () {
      final ranked = [
        _video('seen-top'),
        _video('unseen'),
        _video('new'),
        _video('seen-2'),
      ];

      final result = VideoFeedController.rotateForRefresh(
        ranked,
        seenIds: {'seen-top', 'seen-2'},
        pendingNewIds: {'new'},
        currentId: 'seen-top',
      );

      expect(result.map((v) => v.id), ['new', 'unseen', 'seen-top', 'seen-2']);
    });

    test('current front video never stays first after refresh', () {
      final ranked = [_video('current'), _video('b'), _video('c')];

      final result = VideoFeedController.rotateForRefresh(
        ranked,
        seenIds: const {},
        pendingNewIds: const {},
        currentId: 'current',
      );

      expect(result.first.id, isNot('current'));
    });

    test('duplicate files and one creator do not fill the front', () {
      Video post(String id, String creator, String url) =>
          Video(id: id, userId: creator, videoUrl: url);
      final result = VideoFeedController.rotateForRefresh(
        [
          post('a1', 'a', 'same.mp4'),
          post('a2', 'a', 'same.mp4'),
          post('a3', 'a', 'a3.mp4'),
          post('b1', 'b', 'b1.mp4'),
          post('a4', 'a', 'a4.mp4'),
        ],
        seenIds: const {},
        pendingNewIds: const {},
      );
      expect(result.map((v) => v.id), ['a1', 'b1', 'a3', 'a4']);
    });

    test('all seen still rotates the front video away', () {
      final ranked = [_video('a'), _video('b'), _video('c')];

      final result = VideoFeedController.rotateForRefresh(
        ranked,
        seenIds: {'a', 'b', 'c'},
        pendingNewIds: const {},
        currentId: 'a',
      );

      expect(result.first.id, 'b');
      expect(result.map((v) => v.id), containsAll(['a', 'b', 'c']));
    });
  });
}
