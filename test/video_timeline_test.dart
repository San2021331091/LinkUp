import 'package:flutter_test/flutter_test.dart';
import 'package:vibely/models/video_timeline.dart';

void main() {
  test('music waits once and loops only the selected source range', () {
    final trim = MusicTrim(15000).select(2500, 3800);
    expect(trim.positionMs(4499, 4500), isNull);
    expect(trim.positionMs(4500, 4500), 2500);
    expect(trim.positionMs(5799, 4500), 3799);
    expect(trim.positionMs(5800, 4500), 2500);
    expect(trim.positionMs(7101, 4500), 2501);
  });

  test('invalid or collapsed audio trims cannot create empty loops', () {
    expect(() => MusicTrim(0), throwsStateError);
    final trim = MusicTrim(3000).select(1000, 2000);
    expect(trim.select(1800, 1800), same(trim));
    expect(trim.select(1800, 1801), same(trim));
    expect(trim.select(-1, 2000), same(trim));
    expect(trim.select(1000, 3001), same(trim));
    expect(MusicTrim(80).positionMs(95, 0), 15);
  });

  test('draft music times follow the actual file duration', () {
    final trim = MusicTrim(
      3500,
      draft: {'musicTrimStart': 1.543, 'musicTrimEnd': 4.0},
    );
    expect(trim.startMs, 1543);
    expect(trim.endMs, 3500);
    final shortened = MusicTrim(
      900,
      draft: {'musicTrimStart': 2, 'musicTrimEnd': 3},
    );
    expect(shortened.startMs, 0);
    expect(shortened.endMs, 900);
  });

  const a = VideoClip(
    path: 'a',
    durationMs: 8000,
    aspect: 9 / 16,
    startMs: 5000,
    endMs: 8000,
  );
  const b = VideoClip(
    path: 'b',
    durationMs: 4000,
    aspect: 16 / 9,
    endMs: 1800,
    transition: 'fade',
  );

  test('a split on a duplicate only affects the active copy', () {
    final original = VideoTimeline([a]);
    final copies = original.duplicate(0);
    final cut = copies.split(1, 6200)!;
    expect(original.clips, [a]);
    expect(cut.clips.map((c) => c.lengthMs), [3000, 1200, 1800]);
    expect(cut.clips.first, a);
    expect(cut.positionMs(2, 6200), 4200);
    expect(cut.locate(4200), (index: 2, sourceMs: 6200));
    expect(cut.locate(6000), (index: 2, sourceMs: 7999));
    expect(cut.split(1, 5100), isNull);
    // A duplicate is a new cut: it does not replay the transition that
    // belonged to the boundary before the original clip.
    expect(VideoTimeline([b]).duplicate(0).clips.last.transition, 'none');
  });

  test('mixed sources can end before the first trim starts', () {
    final timeline = VideoTimeline([b, a]).move(1, 0);
    expect(timeline.lengthMs, 4800);
    expect(timeline.locate(3000), (index: 1, sourceMs: 0));
    expect(timeline.clips.last.toMap()['videoPath'], 'b');
    final trimmed = timeline.replace(1, b.copyWith(startMs: 900));
    expect(trimmed.clips.first, a);
    expect(trimmed.lengthMs, 3900);
    expect(trimmed.remove(0).clips.single.transition, 'fade');
  });

  test('draft keeps repeated source references, trims and transitions', () {
    final saved = VideoTimeline([b, a, b]).save(['a', 'b']);
    expect(saved.any((r) => r.containsKey('videoPath')), isFalse);
    final restored = VideoTimeline.restore(
      {'clips': saved},
      a,
      (id) => 'draft$id',
    );
    expect(restored.clips.map((c) => c.path), ['draft1', 'draft0', 'draft1']);
    expect(restored.clips.last.transition, 'fade');
    expect(restored.lengthMs, 6600);
    final legacy = VideoTimeline.restore(
      {
        'segments': [
          [3, 4],
          [1, 2.5],
        ],
      },
      a,
      (_) => null,
    );
    expect(legacy.lengthMs, 2500);
  });
}
