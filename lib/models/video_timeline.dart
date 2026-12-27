/// The music source range is independent of the video playback speed.
class MusicTrim {
  const MusicTrim._(this.durationMs, this.startMs, this.endMs);

  final int durationMs;
  final int startMs;
  final int endMs;

  factory MusicTrim(int durationMs, {Map<String, dynamic>? draft}) {
    if (durationMs <= 0) {
      throw StateError('This audio file has no playable duration.');
    }
    final full = MusicTrim._(durationMs, 0, durationMs);
    int readMs(String key, int fallback) {
      final seconds = draft?[key];
      if (seconds is! num || !seconds.isFinite) return fallback;
      return (seconds * 1000).round().clamp(0, durationMs);
    }

    return full.select(
      readMs('musicTrimStart', 0),
      readMs('musicTrimEnd', durationMs),
    );
  }

  MusicTrim select(int start, int end) {
    // The preview player reports its position every 100 ms. Avoid creating
    // thousands of tiny repeats when the two trim handles meet.
    if (start < 0 || end > durationMs || end - start < 100) return this;
    return MusicTrim._(durationMs, start, end);
  }

  int? positionMs(int elapsedMs, int delayMs) => elapsedMs < delayMs
      ? null
      : startMs + (elapsedMs - delayMs) % (endMs - startMs);
}

/// All source ranges are half-open and use integer milliseconds. Two
/// positions in a timeline may refer to exactly the same source frames.
class VideoClip {
  const VideoClip({
    required this.path,
    required this.durationMs,
    required this.aspect,
    this.startMs = 0,
    required this.endMs,
    this.transition = 'none',
  }) : assert(startMs >= 0 && endMs > startMs && endMs <= durationMs),
       assert(aspect > 0);

  final String path;
  final int durationMs;
  final double aspect;
  final int startMs;
  final int endMs;
  final String transition;

  int get lengthMs => endMs - startMs;

  VideoClip copyWith({int? startMs, int? endMs, String? transition}) =>
      VideoClip(
        path: path,
        durationMs: durationMs,
        aspect: aspect,
        startMs: startMs ?? this.startMs,
        endMs: endMs ?? this.endMs,
        transition: transition ?? this.transition,
      );

  Map<String, Object> toMap() => {
    'videoPath': path,
    'durationMs': durationMs,
    'aspect': aspect,
    'startMs': startMs,
    'endMs': endMs,
    'transition': transition,
  };
}

class VideoTimeline {
  VideoTimeline(Iterable<VideoClip> items) : clips = List.unmodifiable(items) {
    if (clips.isEmpty) throw ArgumentError('Keep at least one clip.');
  }

  final List<VideoClip> clips;
  int get lengthMs => offsetMs(clips.length);
  int offsetMs(int index) =>
      clips.take(index).fold(0, (sum, clip) => sum + clip.lengthMs);

  int positionMs(int index, int sourceMs) {
    final clip = clips[index];
    return offsetMs(index) + (sourceMs - clip.startMs).clamp(0, clip.lengthMs);
  }

  ({int index, int sourceMs}) locate(int positionMs) {
    var remaining = positionMs.clamp(0, lengthMs - 1);
    for (var i = 0; i < clips.length; i++) {
      final clip = clips[i];
      if (remaining < clip.lengthMs) {
        return (index: i, sourceMs: clip.startMs + remaining);
      }
      remaining -= clip.lengthMs;
    }
    throw StateError('Invalid timeline position.');
  }

  VideoTimeline replace(int index, VideoClip clip) =>
      VideoTimeline([...clips]..[index] = clip);

  VideoTimeline duplicate(int index) => VideoTimeline(
    [...clips]..insert(
      index + 1,
      // The copy starts a new cut; it must not replay the transition
      // that belonged to the boundary before the original clip.
      clips[index].copyWith(transition: 'none'),
    ),
  );

  VideoTimeline move(int index, int target) {
    final result = [...clips];
    result.insert(target, result.removeAt(index));
    return VideoTimeline(result);
  }

  VideoTimeline remove(int index) => VideoTimeline([...clips]..removeAt(index));

  VideoTimeline? split(int index, int sourceMs) {
    final clip = clips[index];
    if (sourceMs - clip.startMs < 300 || clip.endMs - sourceMs < 300) {
      return null;
    }
    return VideoTimeline([
      ...clips.take(index),
      clip.copyWith(endMs: sourceMs),
      clip.copyWith(startMs: sourceMs, transition: 'none'),
      ...clips.skip(index + 1),
    ]);
  }

  List<Map<String, Object>> save(List<String> paths) => [
    for (final clip in clips)
      {
        ...clip.toMap()..remove('videoPath'),
        'source': paths.indexOf(clip.path),
      },
  ];

  static VideoTimeline restore(
    Map<String, dynamic> settings,
    VideoClip original,
    String? Function(int) source, {
    void Function()? onSkippedClip,
  }) {
    final result = <VideoClip>[];
    final entries = settings['clips'];
    if (entries is List) {
      for (final item in entries) {
        if (item case {
          'source': int id,
          'durationMs': int duration,
          'aspect': num aspect,
          'startMs': int start,
          'endMs': int end,
        } when id >= 0 && start >= 0 && start < end && end <= duration &&
            aspect.isFinite && aspect > 0) {
          final path = source(id);
          if (path != null) {
            result.add(VideoClip(
              path: path,
              durationMs: duration,
              aspect: aspect.toDouble(),
              startMs: start,
              endMs: end,
              transition: item['transition'] is String ? item['transition'] as String : 'none',
            ));
            continue;
          }
        }
        onSkippedClip?.call();
      }
    } else {
      // Older drafts stored ranges in seconds from a single file.
      final ranges =
          settings['segments'] ??
          [
            [
              settings['start'] ?? 0,
              settings['end'] ?? original.durationMs / 1000,
            ],
          ];
      final transitions = settings['transitions'];
      if (ranges is List) {
        for (final (i, pair) in ranges.indexed) {
          if (pair is! List || pair.length != 2) continue;
          int ms(num s) => (s * 1000).round().clamp(0, original.durationMs);
          final start = ms(pair[0]);
          final end = ms(pair[1]);
          if (end <= start) continue;
          result.add(
            original.copyWith(
              startMs: start,
              endMs: end,
              transition: transitions is List && i < transitions.length
                  ? transitions[i] as String
                  : 'none',
            ),
          );
        }
      }
    }
    return VideoTimeline(result.isEmpty ? [original] : result);
  }
}
