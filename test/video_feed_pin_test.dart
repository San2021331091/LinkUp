import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:vibely/controller/video_feed_controller.dart';
import 'package:vibely/models/video.dart';

Video _video(String id) => Video(id: id, userId: 'u1', videoUrl: '');

void main() {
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
}
