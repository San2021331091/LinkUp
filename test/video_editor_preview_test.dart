import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vibely/screens/video_editor_screen.dart';
import 'package:vibely/services/video_editor_draft.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

class _Draft implements VideoEditorDraft {
  @override
  final directory = Directory.systemTemp;
  @override
  final video = File('source.mp4');
  @override
  final settings = <String, dynamic>{
    'musicTrimStart': 1.5,
    'musicTrimEnd': 2.5,
    'musicDelay': 4.5,
    'musicTitle': 'Test tone',
  };
  @override
  File? asset(String key) => key == 'music' ? File('tone.wav') : null;
}

class _Players extends VideoPlayerPlatform {
  final positions = <int, Duration>{};
  final playing = <int>{};
  static const video = 1, music = 2;

  @override
  Future<void> init() async {}
  @override
  Future<void> dispose(int playerId) async {}
  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}
  @override
  Future<int> createWithOptions(VideoCreationOptions options) async =>
      options.dataSource.uri!.endsWith('.wav') ? music : video;
  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => Stream.value(
    VideoEvent(
      eventType: VideoEventType.initialized,
      duration: const Duration(seconds: 15),
      size: playerId == video ? const Size(720, 1280) : Size.zero,
    ),
  );
  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();
  @override
  Future<void> play(int playerId) async => playing.add(playerId);
  @override
  Future<void> pause(int playerId) async => playing.remove(playerId);
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {}
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<Duration> getPosition(int playerId) async =>
      positions[playerId] ?? Duration.zero;
  @override
  Future<void> seekTo(int playerId, Duration position) async {
    positions[playerId] = position;
  }
}

void main() {
  late _Players players;
  setUp(() {
    final previous = VideoPlayerPlatform.instance;
    players = _Players();
    VideoPlayerPlatform.instance = players;
    addTearDown(() => VideoPlayerPlatform.instance = previous);
  });

  Future<void> openEditor(WidgetTester tester, _Draft draft) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: VideoEditorScreen(
              videoFile: draft.video,
              draft: draft,
              embedded: true,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('Music'));
    await tester.pump();
  }

  testWidgets('music preview stops at the trim end and resets its button', (
    tester,
  ) async {
    await openEditor(tester, _Draft());
    final play = find.byTooltip('Play music');
    await tester.ensureVisible(play);
    await tester.pump();
    await tester.tap(play);
    await tester.pump();
    expect(players.playing, {_Players.music});
    expect(
      players.positions[_Players.music],
      const Duration(milliseconds: 1500),
    );
    players.positions[_Players.music] = const Duration(milliseconds: 2500);
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump();
    expect(players.playing, isEmpty);
    expect(play, findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('timeline applies music delay once, then repeats the trim', (
    tester,
  ) async {
    await openEditor(tester, _Draft());
    expect(players.playing, {_Players.video});
    players.positions[_Players.video] = const Duration(milliseconds: 4500);
    await tester.pump(const Duration(milliseconds: 100));
    expect(players.playing, {_Players.video, _Players.music});
    expect(
      players.positions[_Players.music],
      const Duration(milliseconds: 1500),
    );
    players.positions[_Players.video] = const Duration(milliseconds: 5500);
    players.positions[_Players.music] = const Duration(milliseconds: 2500);
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      players.positions[_Players.music],
      const Duration(milliseconds: 1500),
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('delay after a sped-up video warns before export', (
    tester,
  ) async {
    final draft = _Draft()..settings.addAll({'speed': 2, 'musicDelay': 8});
    await openEditor(tester, draft);
    expect(find.textContaining('Reduce the delay'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
