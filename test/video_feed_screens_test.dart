import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:vibely/controller/comment_controller.dart';
import 'package:vibely/controller/video_feed_controller.dart';
import 'package:vibely/models/user.dart';
import 'package:vibely/models/video.dart';
import 'package:vibely/screens/following_video_screen.dart';
import 'package:vibely/screens/for_you_video_screen.dart';
import 'package:vibely/screens/home_screen.dart';
import 'package:vibely/widgets/video_player_item.dart';

void main() {
  late VideoFeedController feedController;

  setUp(() {
    GoogleFonts.config.allowRuntimeFetching = false;
    Get.testMode = true;
    feedController = Get.put(VideoFeedController(autoFetch: false));
    Get.put(CommentController(), permanent: true);

    feedController.usersCache['u1'] = User(uid: 'u1', name: 'Alice');
    feedController.usersCache['u2'] = User(uid: 'u2', name: 'Bob');

    feedController.forYouVideos.assignAll([
      Video(
        id: 'v1',
        userId: 'u1',
        artistSongName: 'Midnight Vibes',
        descriptionTags: 'Chilling in the city #night #music',
        videoUrl: '',
        thumbnailUrl: '',
        likesCount: 10,
        commentsCount: 4,
        viewsCount: 1250,
      ),
    ]);

    feedController.followingVideos.assignAll([
      Video(
        id: 'v2',
        userId: 'u2',
        artistSongName: 'Morning Flow',
        descriptionTags: 'Daily routine #fitness',
        videoUrl: '',
        thumbnailUrl: '',
        likesCount: 25,
        commentsCount: 3,
        viewsCount: 500,
      ),
    ]);
  });

  tearDown(() {
    Get.reset();
  });

  test(
    'realtime inserts update the badge once without replacing the current video',
    () {
      final newVideo = {
        'id': 'v-new',
        'user_id': 'u2',
        'artist_song_name': 'Fresh upload',
        'description_tags': '#new',
        'video_url': 'https://example.test/video.mp4',
        'thumbnail_url': 'https://example.test/thumbnail.jpg',
        'likes_count': 0,
        'comments_count': 0,
        'views_count': 0,
        'created_at': '2026-12-04T00:00:00.000Z',
      };

      feedController.handleVideoInsert(newVideo);
      feedController.handleVideoInsert(newVideo);

      expect(feedController.forYouVideos.single.id, 'v1');
      expect(feedController.pendingNewVideoCount.value, 1);
    },
  );

  Widget wrapWithSize(Widget child, Size size) {
    return GetMaterialApp(
      home: MediaQuery(
        data: MediaQueryData(size: size),
        child: SizedBox(width: size.width, height: size.height, child: child),
      ),
    );
  }

  testWidgets(
    'ForYouVideoScreen renders feed, likes, mute, and keeps Following separate',
    (tester) async {
      var switchedToFollowing = false;
      await tester.pumpWidget(
        wrapWithSize(
          ForYouVideoScreen(
            onSwitchToFollowing: () => switchedToFollowing = true,
          ),
          const Size(390, 844),
        ),
      );
      await tester.pump();

      expect(find.text('For You'), findsOneWidget);
      expect(find.text('Following'), findsOneWidget);
      expect(find.text('@Alice'), findsOneWidget);
      expect(find.text('Midnight Vibes'), findsOneWidget);
      expect(find.text('10'), findsOneWidget);
      expect(find.text('4'), findsOneWidget);
      expect(find.text('1.3K'), findsOneWidget);

      // Following feed remains untouched.
      expect(feedController.followingVideos.length, 1);
      expect(feedController.followingVideos.first.id, 'v2');

      // Tap Like button -> increments count optimistically.
      await tester.tap(find.byIcon(Icons.favorite_border_rounded));
      await tester.pump();
      expect(find.text('11'), findsOneWidget);

      // Tap Mute button -> toggles icon.
      expect(find.byIcon(Icons.volume_up_rounded), findsOneWidget);
      await tester.tap(find.byIcon(Icons.volume_up_rounded));
      await tester.pump();
      expect(find.byIcon(Icons.volume_off_rounded), findsOneWidget);

      // Tap Following header tab -> triggers callback.
      await tester.tap(find.text('Following'));
      await tester.pump();
      expect(switchedToFollowing, isTrue);
    },
  );

  testWidgets('refresh button and pull rotate through distinct posts', (
    tester,
  ) async {
    Get.delete<VideoFeedController>();
    final feed = Get.put(
      VideoFeedController(
        autoFetch: false,
        loadVideos: () async => [
          for (final id in ['one', 'two', 'three'])
            Video(id: id, videoUrl: '', userId: 'u1'),
        ],
      ),
    );
    feed.usersCache['u1'] = User(uid: 'u1', name: 'Alice');
    await feed.fetchVideos();
    await tester.pumpWidget(
      wrapWithSize(const ForYouVideoScreen(), const Size(390, 844)),
    );
    await tester.pump();
    String activeId() => tester
        .widgetList<VideoPlayerItem>(find.byType(VideoPlayerItem))
        .singleWhere((v) => v.isActive)
        .videoId;
    final first = activeId();
    await tester.tap(find.byTooltip('Refresh feed'));
    await tester.pumpAndSettle();
    final second = activeId();
    await tester.drag(find.byType(PageView), const Offset(0, 450));
    await tester.pumpAndSettle();
    expect({first, second, activeId()}, {'one', 'two', 'three'});
  });

  testWidgets(
    'a link resets a scrolled feed and activates only the linked post',
    (tester) async {
      feedController.forYouVideos.addAll([
        Video(id: 'older', userId: 'u2', videoUrl: ''),
        Video(id: 'third', userId: 'u1', videoUrl: ''),
      ]);
      feedController.onForYouPageChanged(1);
      await tester.pumpWidget(
        wrapWithSize(const ForYouVideoScreen(), const Size(390, 844)),
      );
      await tester.pump();
      String activeId() => tester
          .widgetList<VideoPlayerItem>(find.byType(VideoPlayerItem))
          .singleWhere((item) => item.isActive)
          .videoId;
      expect(activeId(), 'older');
      feedController.openVideoInForYou(
        Video(id: 'linked', userId: 'u2', videoUrl: ''),
      );
      await tester.pump();
      await tester.pump();
      expect(activeId(), 'linked');
      expect(feedController.pinnedForYouVideoId, 'linked');
    },
  );

  testWidgets(
    'FollowingVideoScreen renders followed creator video and switches to For You',
    (tester) async {
      var switchedToForYou = false;
      await tester.pumpWidget(
        wrapWithSize(
          FollowingVideoScreen(onSwitchToForYou: () => switchedToForYou = true),
          const Size(390, 844),
        ),
      );
      await tester.pump();

      expect(find.text('@Bob'), findsOneWidget);
      expect(find.text('Morning Flow'), findsOneWidget);
      expect(find.text('25'), findsOneWidget);
      expect(find.text('500'), findsOneWidget);

      await tester.tap(find.text('For You'));
      await tester.pump();
      expect(switchedToForYou, isTrue);
    },
  );

  testWidgets('FollowingVideoScreen displays actionable empty states', (
    tester,
  ) async {
    feedController.followingVideos.clear();
    feedController.isFollowingListEmpty.value = true;

    var wentToForYou = false;
    var wentToDiscover = false;

    await tester.pumpWidget(
      wrapWithSize(
        FollowingVideoScreen(
          onSwitchToForYou: () => wentToForYou = true,
          onSwitchToDiscover: () => wentToDiscover = true,
        ),
        const Size(390, 844),
      ),
    );
    await tester.pump();

    expect(find.text('Follow creators to fill this feed'), findsOneWidget);
    await tester.tap(find.text('Explore For You'));
    await tester.pump();
    expect(wentToForYou, isTrue);

    await tester.tap(find.text('Discover Creators'));
    await tester.pump();
    expect(wentToDiscover, isTrue);

    // When following creators exist but have no videos yet.
    feedController.isFollowingListEmpty.value = false;
    await tester.pump();
    expect(find.text('No videos from followed creators yet'), findsOneWidget);
  });

  testWidgets(
    'Responsive across compact mobile, tablet theater mode, and empty video URL',
    (tester) async {
      // Compact mobile (320 x 568) - should not overflow.
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        wrapWithSize(const ForYouVideoScreen(), const Size(320, 568)),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text("Couldn't load video"), findsOneWidget);
      expect(find.byType(VideoPlayerItem), findsOneWidget);

      // Tablet/wide screen (1024 x 768) - theater layout with outside rail.
      feedController.forYouVideos.add(
        Video(
          id: 'v3',
          userId: 'u2',
          artistSongName: 'Second Track',
          descriptionTags: '#wide',
          videoUrl: '',
          likesCount: 2,
          commentsCount: 0,
          viewsCount: 10,
        ),
      );
      tester.view.physicalSize = const Size(1024, 768);
      await tester.pumpWidget(
        wrapWithSize(const ForYouVideoScreen(), const Size(1024, 768)),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byIcon(Icons.keyboard_arrow_down_rounded), findsOneWidget);
    },
  );

  testWidgets('Comment button opens CommentSheet cleanly', (tester) async {
    await tester.pumpWidget(
      wrapWithSize(const ForYouVideoScreen(), const Size(390, 844)),
    );
    await tester.pump();

    await tester.tap(find.byIcon(Icons.chat_bubble_rounded));
    await tester.pumpAndSettle();

    expect(find.text('0 Comments'), findsOneWidget);
    expect(find.text('No comments yet'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'HomeScreen switches smoothly between For You and Following tabs on compact screens',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        wrapWithSize(const HomeScreen(), const Size(320, 640)),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        tester.getSize(find.byType(ForYouVideoScreen)).height,
        greaterThan(400),
      );

      // Starts on For You (Home tab).
      expect(find.text('@Alice'), findsOneWidget);

      // Switch to Following tab via bottom nav (label "Following" in nav + top pill).
      await tester.tap(find.byIcon(Icons.people_rounded));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('@Bob'), findsOneWidget);

      // Switch back to For You via top switcher pill.
      await tester.tap(find.text('For You'));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('@Alice'), findsOneWidget);
    },
  );
}
