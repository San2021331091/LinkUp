import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:vibely/models/video_timeline.dart';
import 'package:vibely/services/device_video_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';
import 'package:video_thumbnail/video_thumbnail.dart';
import 'package:vibely/models/jamendo_track.dart';
import 'package:vibely/services/jamendo_music_service.dart';
import 'package:vibely/services/video_audio_editor.dart';
import 'package:vibely/services/video_edit_service.dart';
import 'package:vibely/services/video_editor_draft.dart';
import 'package:vibely/widgets/jamendo_track_picker_sheet.dart';
import 'package:vibely/widgets/jiosaavn_track_picker_sheet.dart';
import 'package:vibely/widgets/pixabay_image_picker_sheet.dart';

/// One emoji sticker placed on the video. Position is normalized
/// (0..1) so preview and export agree at any resolution.
class _Sticker {
  _Sticker(this.emoji, this.position, {this.scale = 1});

  final String emoji;
  Offset position;
  double scale;
}

class VideoEditorResult {
  const VideoEditorResult(
    this.file, {
    this.audioTrackName,
    this.musicCredit,
    required this.keepsOriginalSound,
  });

  final File file;
  final String? audioTrackName;
  final String? musicCredit;
  final bool keepsOriginalSound;
}

class VideoEditorScreen extends StatefulWidget {
  const VideoEditorScreen({
    super.key,
    required this.videoFile,
    this.draft,
    this.embedded = false,
  });

  final File videoFile;
  final VideoEditorDraft? draft;

  /// Embedded mode renders every editor control inline inside the main
  /// upload screen. There is no separate editor screen to open: the
  /// upload screen scrolls through preview, timeline, music trim &
  /// delay, text, filters, background and overlay, then Upload
  /// exports these edits first.
  final bool embedded;

  @override
  State<VideoEditorScreen> createState() => VideoEditorScreenState();
}

class VideoEditorScreenState extends State<VideoEditorScreen> {
  static const _cropRatios = <(String, double?)>[
    ('Original', null),
    ('9:16', 9 / 16),
    ('1:1', 1),
    ('16:9', 16 / 9),
  ];
  static const _filters = <String, List<double>?>{
    'Normal': null,
    'Bright': [
      1.08,
      0,
      0,
      0,
      12,
      0,
      1.08,
      0,
      0,
      12,
      0,
      0,
      1.08,
      0,
      12,
      0,
      0,
      0,
      1,
      0,
    ],
    'Warm': [
      1.08,
      0,
      0,
      0,
      6,
      0,
      1.01,
      0,
      0,
      0,
      0,
      0,
      .87,
      0,
      0,
      0,
      0,
      0,
      1,
      0,
    ],
    'Cool': [
      .88,
      0,
      0,
      0,
      0,
      0,
      1.01,
      0,
      0,
      0,
      0,
      0,
      1.12,
      0,
      8,
      0,
      0,
      0,
      1,
      0,
    ],
    'B&W': [
      .213,
      .715,
      .072,
      0,
      0,
      .213,
      .715,
      .072,
      0,
      0,
      .213,
      .715,
      .072,
      0,
      0,
      0,
      0,
      0,
      1,
      0,
    ],
    'Vintage': [
      .393,
      .769,
      .189,
      0,
      0,
      .349,
      .686,
      .168,
      0,
      0,
      .272,
      .534,
      .131,
      0,
      0,
      0,
      0,
      0,
      1,
      0,
    ],
  };

  late VideoPlayerController _player;
  VideoPlayerController? _overlayPlayer;
  VideoPlayerController? _musicPlayer;
  File? _overlayFile;
  File? _musicFile;
  String? _overlayType;
  String? _musicTitle;
  String? _musicCredit;
  bool _ownsMusic = false;
  bool _ready = false;
  bool _busy = false;
  bool _seeking = false;
  bool _allowPop = false;
  bool _confirming = false;
  VideoEditorResult? _embeddedResult;
  String? _lastExportError;
  String? _previewError;
  late VideoClip _original;
  late String _playerPath;
  late VideoTimeline _timeline;
  List<VideoClip> get _segments => _timeline.clips;
  final _imports = <File>[];
  final _undo = <(VideoTimeline, int)>[];
  final _redo = <(VideoTimeline, int)>[];
  bool _trimming = false;
  int _currentSegment = 0;
  int _thumbnailRevision = 0;
  final Map<(String, int), Uint8List> _thumbnails = {};
  double _backgroundScale = .9;
  double? _scrubMs;
  final _stripController = ScrollController();
  Future<void>? _scrubSeek;
  List<String> get _draftPaths =>
      {widget.videoFile.path, for (final c in _segments) c.path}.toList();
  double? _crop = 9 / 16;
  double _speed = 1;
  double _originalVolume = 1;
  double _musicVolume = .65;
  // Trim audio + delay live on the editor main screen (Sound section),
  // not in a separate sheet: which part of the song plays, and how
  // many seconds into the video it starts.
  MusicTrim? _musicTrim;
  double _musicDelay = 0;
  bool _muted = false;
  String _filter = 'Normal';
  String _caption = '';
  String _font = 'Sans';
  Color _captionColor = Colors.white;
  final List<_Sticker> _stickers = [];
  int? _selectedSticker;
  Offset _captionPosition = const Offset(.5, .2);
  Offset _overlayPosition = const Offset(.72, .72);
  double _overlayScale = .26;
  double _overlayAspect = 1.4;
  // Background: 'fill' crops to fill the frame (default); 'fit' shows
  // the whole video over a color or image background.
  String _backgroundMode = 'fill';
  Color _backgroundColor = Colors.black;
  File? _backgroundFile;
  // CapCut-style tool bar: preview and timeline stay on top, one
  // tool panel opens at a time instead of every section stacked.
  String _tool = 'trim';
  bool _musicPreviewPlaying = false;
  bool _syncingMusic = false;
  // Transition preview: 0 to 1 over the first 400 ms of a clip,
  // matching what export renders.
  final ValueNotifier<double> _transitionProgress = ValueNotifier(1);
  Timer? _transitionTimer;

  double get _aspect => (_crop ?? _original.aspect).clamp(.2, 5);
  int get _positionMs => _timeline.positionMs(
    _currentSegment,
    _player.value.position.inMilliseconds,
  );
  double get _elapsed => _positionMs / 1000 / _speed;
  double get _audibleVolume => _muted ? 0 : _originalVolume;
  double get _musicDuration => (_musicTrim?.durationMs ?? 0) / 1000;
  double get _musicTrimStart => (_musicTrim?.startMs ?? 0) / 1000;
  double get _musicTrimEndValue => (_musicTrim?.endMs ?? 0) / 1000;
  int get _musicDelayMs => (_musicDelay * 1000).round();
  int get _outputDurationMs => (_timeline.lengthMs / _speed).round();

  @override
  void initState() {
    super.initState();
    _playerPath = widget.videoFile.path;
    _player = VideoPlayerController.file(
      widget.videoFile,
      videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
    )..addListener(_checkTrim);
    unawaited(_initialize());
  }

  Future<void> _initialize() async {
    try {
      await _player.initialize();
      if (_player.value.duration.inMilliseconds <= 0) {
        throw StateError('This video has no playable duration.');
      }
      if (!mounted) return;
      _original = _clipFor(widget.videoFile, _player);
      final missing = <String>{};
      _restoreDraft(missing);
      await _player.setVolume(_audibleVolume);
      await _player.setPlaybackSpeed(_speed);
      await _loadSource(_segments.first);
      await _player.seekTo(Duration(milliseconds: _segments.first.startMs));
      // Optional draft assets must never make the whole editor unusable:
      // a missing background, overlay or song is dropped and the clips
      // themselves stay editable.
      if (_backgroundFile != null) {
        try {
          final (normalized, _) = await _normalizeImage(_backgroundFile!);
          _backgroundFile = normalized;
        } catch (_) {
          _backgroundFile = null;
          missing.add('background');
        }
      }
      if (_overlayFile != null) {
        try {
          await _setOverlay(_overlayFile!, _overlayType == 'video');
        } catch (_) {
          _overlayFile = null;
          _overlayType = null;
          missing.add('overlay');
        }
      }
      if (_musicFile != null) {
        try {
          await _setMusic(
            _musicFile!,
            _musicTitle ?? 'Music',
            credit: _musicCredit,
            owned: false,
            keepTrimAndDelay: true,
          );
        } catch (_) {
          _musicFile = null;
          _musicTitle = null;
          _musicCredit = null;
          missing.add('music');
        }
      }
      if (!mounted) return;
      setState(() => _ready = true);
      if (missing.isNotEmpty) {
        _show(
          'Could not restore ${missing.join(', ')}. Review the draft before uploading.',
        );
      }
      unawaited(_loadThumbnails());
      await _play();
    } catch (error) {
      if (mounted) {
        debugPrint('Video preview failed: $error');
        setState(
          () => _previewError =
              'Could not preview this file. Choose another video.',
        );
      }
    }
  }

  void _restoreDraft(Set<String> missing) {
    final draft = widget.draft;
    final settings = draft?.settings ?? const <String, dynamic>{};
    double number(String key, double fallback) {
      final value = settings[key];
      return value is num && value.isFinite ? value.toDouble() : fallback;
    }

    Offset position(String key, Offset fallback) => Offset(
      number('${key}X', fallback.dx).clamp(0, 1).toDouble(),
      number('${key}Y', fallback.dy).clamp(0, 1).toDouble(),
    );
    try {
      _timeline = VideoTimeline.restore(
        settings,
        _original,
        (id) => id == 0 ? widget.videoFile.path : draft?.asset('clip$id')?.path,
        onSkippedClip: () => missing.add('some clips'),
      );
    } catch (_) {
      // A damaged draft or a missing imported clip falls back to the
      // original video instead of leaving the editor with no preview.
      _timeline = VideoTimeline([_original]);
      missing.add('saved cuts');
    }
    if (draft == null) return;
    final savedCrop = (settings['crop'] as num?)?.toDouble();
    _crop = savedCrop != null && savedCrop.isFinite && savedCrop > 0
        ? savedCrop.clamp(.2, 5).toDouble()
        : null;
    _speed = number('speed', 1).clamp(.5, 2).toDouble();
    final savedFilter = settings['filter'] as String?;
    _filter = _filters.containsKey(savedFilter) ? savedFilter! : 'Normal';
    _originalVolume = number('originalVolume', 1).clamp(0, 1).toDouble();
    _musicVolume = number('musicVolume', .65).clamp(0, 1).toDouble();
    _muted = settings['muted'] == true;
    _caption = settings['caption'] as String? ?? '';
    _font = settings['font'] as String? ?? 'Sans';
    _captionColor = Color(settings['captionColor'] as int? ?? 0xffffffff);
    _captionPosition = position('caption', _captionPosition);
    _stickers.clear();
    final savedStickers = settings['stickers'];
    if (savedStickers is List) {
      for (final entry in savedStickers) {
        if (entry is! Map) continue;
        final emoji = entry['emoji']?.toString() ?? '';
        if (emoji.isEmpty) continue;
        double coord(String key, double fallback) {
          final value = entry[key];
          return value is num && value.isFinite
              ? value.clamp(0, 1).toDouble()
              : fallback;
        }

        final scaleValue = entry['scale'];
        _stickers.add(
          _Sticker(
            emoji,
            Offset(coord('x', .5), coord('y', .7)),
            scale: scaleValue is num && scaleValue.isFinite
                ? scaleValue.clamp(.4, 2.5).toDouble()
                : 1,
          ),
        );
      }
    }
    // Drafts saved before multi-sticker support hold one emoji.
    final legacyEmoji = settings['emoji'] as String? ?? '';
    if (_stickers.isEmpty && legacyEmoji.isNotEmpty) {
      _stickers.add(
        _Sticker(legacyEmoji, position('emoji', const Offset(.5, .7))),
      );
    }
    _selectedSticker = _stickers.isEmpty ? null : _stickers.length - 1;
    _overlayPosition = position('overlay', _overlayPosition);
    _overlayScale = number('overlayScale', .26).clamp(.12, .5).toDouble();
    _backgroundMode = settings['backgroundMode'] == 'fit' ? 'fit' : 'fill';
    if (settings['backgroundMode'] == null &&
        draft.asset('background') != null) {
      _backgroundMode = 'fit';
    }
    _backgroundColor = Color(settings['backgroundColor'] as int? ?? 0xff000000);
    _overlayFile = draft.asset('overlay');
    _backgroundFile = draft.asset('background');
    _backgroundScale = number('backgroundScale', .9).clamp(.4, 1).toDouble();
    _overlayType = settings['overlayType'] == 'video' ? 'video' : 'image';
    _musicFile = draft.asset('music');
    _musicTitle = settings['musicTitle'] as String?;
    _musicCredit = settings['musicCredit'] as String?;
    _musicDelay = number('musicDelay', 0).clamp(0, 10).toDouble();
  }

  @override
  void dispose() {
    for (final file in _imports) {
      unawaited(_delete(file));
    }
    _transitionTimer?.cancel();
    _stripController.dispose();
    _transitionProgress.dispose();
    _player.removeListener(_checkTrim);
    unawaited(_player.dispose());
    unawaited(_overlayPlayer?.dispose());
    _musicPlayer?.removeListener(_checkMusicPreview);
    unawaited(_musicPlayer?.dispose());
    if (_ownsMusic && _musicFile != null) unawaited(_delete(_musicFile!));
    super.dispose();
  }

  Future<void> _delete(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } on FileSystemException {
      // Temporary media can be reclaimed by the system.
    }
  }

  VideoClip _clipFor(File file, VideoPlayerController player) {
    final ms = player.value.duration.inMilliseconds;
    if (ms <= 0 || player.value.size.isEmpty) {
      throw StateError('Choose a playable video.');
    }
    return VideoClip(
      path: file.path,
      durationMs: ms,
      endMs: ms,
      aspect: player.value.aspectRatio,
    );
  }

  Future<VideoPlayerController> _openSource(File file) async {
    final player = VideoPlayerController.file(
      file,
      videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
    );
    try {
      await player.initialize();
      await player.setVolume(_audibleVolume);
      await player.setPlaybackSpeed(_speed);
      _clipFor(file, player);
      return player;
    } catch (_) {
      await player.dispose();
      rethrow;
    }
  }

  Future<void> _loadSource(
    VideoClip clip, [
    VideoPlayerController? prepared,
  ]) async {
    if (_playerPath == clip.path) return;
    final next = prepared ?? await _openSource(File(clip.path));
    if (!mounted) {
      await next.dispose();
      return;
    }
    final old = _player..removeListener(_checkTrim);
    setState(() {
      _player = next..addListener(_checkTrim);
      _playerPath = clip.path;
    });
    await old.dispose();
  }

  Future<void> _play() async {
    if (!_seeking &&
        (_playerPath != _segments[_currentSegment].path ||
            _player.value.isCompleted ||
            _positionMs >= _timeline.lengthMs - 20)) {
      await _seekToSegment(_player.value.isCompleted ? 0 : _currentSegment);
      return;
    }
    if (_musicPreviewPlaying) await _stopMusicPreview();
    if (!mounted) return;
    await _player.play();
    await _overlayPlayer?.play();
    await _syncMusicToVideo();
  }

  Future<void> _syncMusicToVideo() async {
    final music = _musicPlayer;
    final trim = _musicTrim;
    if (music == null ||
        trim == null ||
        _musicPreviewPlaying ||
        _syncingMusic ||
        music.value.hasError) {
      return;
    }
    _syncingMusic = true;
    try {
      final target = trim.positionMs((_elapsed * 1000).round(), _musicDelayMs);
      if (target == null || !_player.value.isPlaying) {
        if (music.value.isPlaying) await music.pause();
        return;
      }
      final position = music.value.position.inMilliseconds;
      if (!music.value.isPlaying ||
          position < trim.startMs ||
          position >= trim.endMs ||
          (position - target).abs() > 250) {
        await music.seekTo(Duration(milliseconds: target));
      }
      if (mounted &&
          music == _musicPlayer &&
          !_musicPreviewPlaying &&
          _player.value.isPlaying &&
          !music.value.isPlaying) {
        await music.play();
      }
    } on PlatformException catch (error) {
      debugPrint('Music preview failed: $error');
    } finally {
      _syncingMusic = false;
    }
  }

  Future<void> _pause() async {
    await _player.pause();
    await _overlayPlayer?.pause();
    await _stopMusicPreview();
  }

  void _checkTrim() {
    if (!mounted ||
        !_ready ||
        _busy ||
        _seeking ||
        _trimming ||
        _scrubMs != null) {
      return;
    }
    final value = _player.value;
    if (!value.isPlaying && !value.isCompleted) return;
    final clip = _segments[_currentSegment];
    if (value.isCompleted || value.position.inMilliseconds >= clip.endMs - 20) {
      unawaited(_seekToSegment((_currentSegment + 1) % _segments.length));
      return;
    }
    if (value.isPlaying && _musicPlayer != null) unawaited(_syncMusicToVideo());
  }

  void _runTransitionPreview(int index) {
    _transitionTimer?.cancel();
    if (index == 0 || _segments[index].transition == 'none') {
      _transitionProgress.value = 1;
      return;
    }
    _transitionProgress.value = 0;
    final started = Stopwatch()..start();
    _transitionTimer = Timer.periodic(const Duration(milliseconds: 16), (
      timer,
    ) {
      _transitionProgress.value = (started.elapsedMilliseconds / 400).clamp(
        0.0,
        1.0,
      );
      if (_transitionProgress.value >= 1) timer.cancel();
    });
  }

  Future<void> _seekToSegment(
    int index, {
    int? sourceMs,
    bool play = true,
    VideoPlayerController? prepared,
  }) async {
    if (_seeking || !mounted) return;
    setState(() => _seeking = true);
    final clip = _segments[index];
    try {
      await _pause();
      await _scrubSeek;
      if (!mounted) return;
      await _loadSource(clip, prepared);
      if (!mounted) return;
      setState(() => _currentSegment = index);
      _revealCurrentClip();
      await _player.seekTo(Duration(milliseconds: sourceMs ?? clip.startMs));
      final overlay = _overlayPlayer;
      if (overlay != null && overlay.value.duration.inMilliseconds > 0) {
        await overlay.seekTo(
          Duration(
            milliseconds:
                (_elapsed * 1000).round() %
                overlay.value.duration.inMilliseconds,
          ),
        );
      }
      if (!mounted) return;
      _transitionTimer?.cancel();
      _transitionProgress.value = 1;
      if (play && !_busy) {
        if (sourceMs == null) _runTransitionPreview(index);
        await _play();
      }
    } catch (error) {
      debugPrint('Clip preview failed: $error');
      if (mounted) {
        _show('Could not play clip ${index + 1}. Try opening the clip again.');
      }
    } finally {
      if (mounted) setState(() => _seeking = false);
    }
  }

  Future<void> _showTransitionPicker(int index) async {
    if (index <= 0 || index >= _segments.length) return;
    final selected = _segments[index].transition;
    final transition = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(title: Text('Transition')),
            for (final option in ['none', 'fade', 'zoom', 'slide'])
              ListTile(
                title: Text(option[0].toUpperCase() + option.substring(1)),
                trailing: option == selected
                    ? const Icon(Icons.check_rounded)
                    : null,
                onTap: () => Navigator.pop(context, option),
              ),
          ],
        ),
      ),
    );
    if (!mounted || transition == null || index >= _segments.length) return;
    _setTransition(index, transition);
  }

  void _snapshot() {
    _undo.add((_timeline, _currentSegment));
    if (_undo.length > 50) _undo.removeAt(0);
    _redo.clear();
  }

  void _apply(VideoTimeline timeline, int index, {bool record = true}) {
    if (record) _snapshot();
    setState(() {
      _timeline = timeline;
      _currentSegment = index;
    });
    unawaited(_loadThumbnails());
    unawaited(_seekToSegment(index, play: false));
  }

  void _history({required bool redo}) {
    final stack = redo ? _redo : _undo;
    if (stack.isEmpty) return;
    (redo ? _undo : _redo).add((_timeline, _currentSegment));
    final (timeline, index) = stack.removeLast();
    _apply(timeline, index, record: false);
  }

  void _setTransition(int index, String transition) {
    _snapshot();
    setState(
      () => _timeline = _timeline.replace(
        index,
        _segments[index].copyWith(transition: transition),
      ),
    );
    final previous = _segments[index - 1];
    unawaited(
      _seekToSegment(
        index - 1,
        sourceMs: math.max(previous.startMs, previous.endMs - 1000),
      ),
    );
  }

  Future<void> _addClip() async {
    if (_busy || _seeking) return;
    setState(() => _busy = true);
    File? file;
    try {
      await _pause();
      file = await DeviceVideoPicker().pickFromStorage();
      if (file == null || !mounted) return;
      final prepared = await _openSource(file);
      if (!mounted) {
        await prepared.dispose();
        return;
      }
      final clip = _clipFor(file, prepared);
      _imports.add(file);
      _snapshot();
      final insertAt = _currentSegment + 1;
      setState(() {
        // Merge at the selected clip, CapCut-style: the new clip goes
        // immediately after it instead of always jumping to the end.
        _timeline = VideoTimeline([..._segments]..insert(insertAt, clip));
        _currentSegment = insertAt;
      });
      unawaited(_loadThumbnails());
      await _seekToSegment(_currentSegment, play: false, prepared: prepared);
    } catch (error) {
      debugPrint('Video import failed: $error');
      if (mounted) {
        _show('Could not add that video. Choose another playable clip.');
      }
    } finally {
      if (file != null && !_imports.contains(file)) await _delete(file);
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _loadThumbnails() async {
    final revision = ++_thumbnailRevision;
    for (final clip in _segments) {
      if (!mounted || revision != _thumbnailRevision) return;
      final key = (clip.path, clip.startMs);
      if (_thumbnails.containsKey(key)) continue;
      try {
        final bytes = await VideoThumbnail.thumbnailData(
          video: clip.path,
          imageFormat: ImageFormat.JPEG,
          timeMs: clip.startMs,
          maxWidth: 160,
          quality: 60,
        );
        if (mounted && bytes != null && revision == _thumbnailRevision) {
          setState(() => _thumbnails[key] = bytes);
        }
      } catch (_) {
        // The numbered clip remains usable without a thumbnail.
      }
    }
  }

  void _splitAtPlayhead() {
    final next = _timeline.split(
      _currentSegment,
      _player.value.position.inMilliseconds,
    );
    if (next == null) {
      _show('Leave at least 0.3 seconds on each side of the cut.');
      return;
    }
    _apply(next, _currentSegment + 1);
  }

  Future<ui.ImageDescriptor> _imageDescriptor(File file) async {
    if (!await file.exists() || await file.length() == 0) {
      throw StateError('That image file is missing. Choose it again.');
    }
    try {
      return await ui.ImageDescriptor.encoded(
        await ui.ImmutableBuffer.fromUint8List(await file.readAsBytes()),
      );
    } catch (_) {
      throw StateError('That image could not be read. Choose another.');
    }
  }

  /// Re-encode any picked/downloaded image as a plain PNG capped at
  /// 1280px. Downloaded stock images can be WebP/CMYK/oversized data
  /// under a .jpg name; the native exporter must never receive that
  /// raw file, which is what surfaced as a platform exception.
  Future<(File, double)> _normalizeImage(File file) async {
    final descriptor = await _imageDescriptor(file);
    try {
      if (descriptor.width <= 0 || descriptor.height <= 0) {
        throw StateError('That image could not be read. Choose another.');
      }
      final aspect = descriptor.width / descriptor.height;
      final scale = math.min(
        1.0,
        1280 / math.max(descriptor.width, descriptor.height),
      );
      final codec = await descriptor.instantiateCodec(
        targetWidth: math.max(1, (descriptor.width * scale).round()),
        targetHeight: math.max(1, (descriptor.height * scale).round()),
      );
      try {
        final frame = await codec.getNextFrame();
        try {
          final png = await frame.image.toByteData(
            format: ui.ImageByteFormat.png,
          );
          if (png == null) {
            throw StateError('That image could not be prepared.');
          }
          final directory = await getTemporaryDirectory();
          final normalized = File(
            '${directory.path}/editor_image_'
            '${DateTime.now().microsecondsSinceEpoch}.png',
          );
          await normalized.writeAsBytes(
            png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
            flush: true,
          );
          _imports.add(normalized);
          return (normalized, aspect);
        } finally {
          frame.image.dispose();
        }
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  }

  void _setBackgroundMode(String mode) {
    setState(() {
      _backgroundMode = mode;
      // At 100% a same-ratio clip covers the whole canvas, so choosing
      // a background would look as if nothing happened. Reveal it.
      if (mode == 'fit' && _backgroundScale >= .99) {
        _backgroundScale = .9;
      }
    });
  }

  Future<void> _setOverlay(File file, bool video) async {
    VideoPlayerController? controller;
    var overlayFile = file;
    try {
      var aspect = 1.4;
      if (video) {
        controller = VideoPlayerController.file(
          file,
          videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
        );
        await controller.initialize();
        if (controller.value.size.isEmpty ||
            controller.value.duration.inMilliseconds <= 0) {
          throw StateError('Choose a playable overlay video.');
        }
        aspect = controller.value.aspectRatio;
        await controller.setVolume(0);
        await controller.setLooping(true);
        await controller.seekTo(
          Duration(
            milliseconds:
                (_elapsed * 1000).round() %
                controller.value.duration.inMilliseconds,
          ),
        );
      } else {
        (overlayFile, aspect) = await _normalizeImage(file);
      }
      if (!mounted) {
        await controller?.dispose();
        return;
      }
      final oldController = _overlayPlayer;
      setState(() {
        _overlayFile = overlayFile;
        _overlayType = video ? 'video' : 'image';
        _overlayAspect = aspect.clamp(.1, 10).toDouble();
        _overlayPlayer = controller;
      });
      await oldController?.dispose();
      if (_player.value.isPlaying) await controller?.play();
    } catch (_) {
      await controller?.dispose();
      rethrow;
    }
  }

  Future<void> _pickOverlay(bool video) async {
    try {
      final selected = video
          ? await ImagePicker().pickVideo(source: ImageSource.gallery)
          : await ImagePicker().pickImage(source: ImageSource.gallery);
      if (selected != null && mounted) {
        await _setOverlay(File(selected.path), video);
      }
    } catch (error) {
      if (mounted) _show('Could not open the overlay: $error');
    }
  }

  Future<void> _pickPixabayOverlay() async {
    try {
      final file = await showModalBottomSheet<File>(
        context: context,
        isScrollControlled: true,
        builder: (_) =>
            const PixabayImagePickerSheet(title: 'LinkUp Image overlay'),
      );
      if (file != null && mounted) await _setOverlay(file, false);
    } catch (error) {
      if (mounted) {
        _show(
          error is StateError
              ? error.message
              : 'Could not open that image. Choose another.',
        );
      }
    }
  }

  Future<void> _pickBackgroundImage({required bool pixabay}) async {
    try {
      File? file;
      if (pixabay) {
        file = await showModalBottomSheet<File>(
          context: context,
          isScrollControlled: true,
          builder: (_) =>
              const PixabayImagePickerSheet(title: 'LinkUp Image background'),
        );
      } else {
        final selected = await ImagePicker().pickImage(
          source: ImageSource.gallery,
        );
        if (selected != null) file = File(selected.path);
      }
      if (file != null && mounted) {
        final (normalized, _) = await _normalizeImage(file);
        if (!mounted) return;
        setState(() => _backgroundFile = normalized);
        _setBackgroundMode('fit');
      }
    } catch (error) {
      if (mounted) {
        _show(
          error is StateError
              ? error.message
              : 'Could not set the background. Choose another image.',
        );
      }
    }
  }

  Future<void> _setMusic(
    File file,
    String title, {
    String? credit,
    required bool owned,
    bool keepTrimAndDelay = false,
  }) async {
    final controller = VideoPlayerController.file(
      file,
      videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
    );
    try {
      await controller.initialize();
      final trim = MusicTrim(
        controller.value.duration.inMilliseconds,
        draft: keepTrimAndDelay ? widget.draft?.settings : null,
      );
      await controller.setLooping(false);
      await controller.setVolume(_musicVolume);
      if (!mounted) {
        await controller.dispose();
        if (owned) await _delete(file);
        return;
      }
      final previous = _musicPlayer;
      final oldFile = _ownsMusic ? _musicFile : null;
      previous?.removeListener(_checkMusicPreview);
      setState(() {
        _musicPlayer = controller..addListener(_checkMusicPreview);
        _musicPreviewPlaying = false;
        _musicTrim = trim;
        if (!keepTrimAndDelay) _musicDelay = 0;
        _musicFile = file;
        _musicTitle = title;
        _musicCredit = credit;
        _ownsMusic = owned;
      });
      await previous?.dispose();
      if (oldFile != null && oldFile.path != file.path) await _delete(oldFile);
    } catch (_) {
      await controller.dispose();
      if (owned) await _delete(file);
      rethrow;
    }
  }

  Future<void> _pickMusic({required String source}) async {
    if (_busy || _seeking) return;
    final resume = _player.value.isPlaying;
    setState(() => _busy = true);
    try {
      await _pause();
      if (!mounted) return;
      if (source == 'jiosaavn') {
        final result = await showModalBottomSheet<JioSaavnPickResult>(
          context: context,
          isScrollControlled: true,
          builder: (_) => const JioSaavnTrackPickerSheet(),
        );
        if (result == null || !mounted) return;
        await _setMusic(
          result.file,
          result.title,
          credit: result.credit,
          owned: true,
        );
      } else if (source == 'jamendo') {
        final track = await showModalBottomSheet<JamendoTrack>(
          context: context,
          isScrollControlled: true,
          builder: (_) => const JamendoTrackPickerSheet(),
        );
        if (track == null || !mounted) return;
        final file = await JamendoMusicService().downloadTrack(track);
        await _setMusic(
          file,
          track.title,
          credit: '${track.title} by ${track.artist}',
          owned: true,
        );
      } else {
        final file = await VideoAudioEditor().pickAudioFromDevice();
        if (file != null) {
          await _setMusic(
            file,
            file.uri.pathSegments.last.replaceFirst(
              RegExp(r'^picked_audio_[a-fA-F0-9-]{36}_'),
              '',
            ),
            owned: true,
          );
        }
      }
    } catch (error) {
      if (mounted) _show('Could not add music: $error');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        if (resume) await _play();
      }
    }
  }

  Future<void> _removeMusic() async {
    final controller = _musicPlayer;
    controller?.removeListener(_checkMusicPreview);
    final file = _ownsMusic ? _musicFile : null;
    setState(() {
      _musicPlayer = null;
      _musicFile = null;
      _musicTitle = null;
      _musicCredit = null;
      _ownsMusic = false;
      _musicTrim = null;
      _musicDelay = 0;
      _musicPreviewPlaying = false;
    });
    await controller?.dispose();
    if (file != null) await _delete(file);
  }

  Map<String, dynamic> _draftSettings() => {
    'clips': _timeline.save(_draftPaths),
    'backgroundScale': _backgroundScale,
    'crop': _crop,
    'speed': _speed,
    'originalVolume': _originalVolume,
    'muted': _muted,
    'musicVolume': _musicVolume,
    'musicTitle': _musicTitle,
    'musicCredit': _musicCredit,
    'musicTrimStart': _musicTrimStart,
    'musicTrimEnd': _musicTrimEndValue == _musicDuration
        ? null
        : _musicTrimEndValue,
    'musicDelay': _musicDelay,
    'filter': _filter,
    'caption': _caption,
    'font': _font,
    'captionColor': _captionColor.toARGB32(),
    'captionX': _captionPosition.dx,
    'captionY': _captionPosition.dy,
    'stickers': [
      for (final sticker in _stickers)
        {
          'emoji': sticker.emoji,
          'x': sticker.position.dx,
          'y': sticker.position.dy,
          'scale': sticker.scale,
        },
    ],
    'backgroundMode': _backgroundMode,
    'backgroundColor': _backgroundColor.toARGB32(),
    'overlayType': _overlayType,
    'overlayX': _overlayPosition.dx,
    'overlayY': _overlayPosition.dy,
    'overlayScale': _overlayScale,
  };

  Future<void> _back() async {
    if (_busy || _confirming) return;
    if (!_ready) {
      _close();
      return;
    }
    _confirming = true;
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Save as draft?'),
        content: const Text(
          'You can reopen your saved edit from Upload. Saving replaces your previous video editor draft.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Keep editing'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, 'discard'),
            child: const Text('Discard changes'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, 'save'),
            child: const Text('Save draft'),
          ),
        ],
      ),
    );
    _confirming = false;
    if (!mounted || choice == null) return;
    if (choice == 'discard') {
      _close();
      return;
    }
    await saveDraftAndExit();
  }

  Future<void> saveDraftAndExit() async {
    if (!_ready || _busy || _seeking) return;
    setState(() => _busy = true);
    try {
      await _pause();
      await VideoEditorDraft.save(
        video: widget.videoFile,
        settings: _draftSettings(),
        additionalVideos: _draftPaths.skip(1).map(File.new).toList(),
        music: _musicFile,
        overlay: _overlayFile,
        background: _backgroundFile,
      );
      if (!mounted) return;
      if (widget.embedded) {
        Navigator.of(context).pop();
      } else {
        _close();
      }
    } catch (error) {
      if (mounted) {
        setState(() => _busy = false);
        _show('Could not save draft: $error');
      }
    }
  }

  void _close([VideoEditorResult? result]) {
    if (widget.embedded) {
      // Inline in the upload screen: hand the result back through
      // exportForUpload instead of popping a route.
      _embeddedResult = result;
      if (mounted) setState(() => _busy = false);
      return;
    }
    setState(() => _allowPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop(result);
    });
  }

  /// Called by the main upload screen when Upload is pressed: renders
  /// every inline edit (trim, crop, music trim/delay, overlay,
  /// background...) and returns the finished file to upload.
  Future<VideoEditorResult?> exportForUpload() async {
    if (!_ready) return null;
    _embeddedResult = null;
    _lastExportError = null;
    await _export();
    if (_embeddedResult == null && _lastExportError != null) {
      throw StateError(_lastExportError!);
    }
    return _embeddedResult;
  }

  bool get isReady => _ready;
  bool get isBusy => _busy;

  TextStyle _captionStyle(double width) => TextStyle(
    color: _captionColor,
    fontSize: width * .076,
    fontWeight: FontWeight.w700,
    fontFamily: switch (_font) {
      'Serif' => 'serif',
      'Mono' => 'monospace',
      _ => null,
    },
    shadows: const [
      Shadow(color: Colors.black, blurRadius: 5, offset: Offset(0, 1)),
    ],
  );

  Future<File?> _renderStickers() async {
    final overlay = _overlayType == 'image' ? _overlayFile : null;
    if (_caption.trim().isEmpty && _stickers.isEmpty && overlay == null) {
      return null;
    }
    // Cap the rendered layer at 1280px tall so a very tall canvas
    // cannot exceed GPU texture limits in the native exporter.
    final width = math.min(540.0, 1280 * _aspect);
    final height = (width / _aspect).round();
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    if (overlay != null) {
      final w = width * _overlayScale;
      final h = math.min(height.toDouble(), w / _overlayAspect);
      final x = (_overlayPosition.dx * width - w / 2).clamp(0.0, width - w);
      final y = (_overlayPosition.dy * height - h / 2).clamp(0.0, height - h);
      await _paintImage(
        canvas,
        overlay,
        Rect.fromLTWH(x, y, w, h),
        BoxFit.contain,
      );
    }
    void paint(String text, TextStyle style, Offset position) {
      if (text.trim().isEmpty) return;
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textAlign: TextAlign.center,
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: width * .94);
      painter.paint(
        canvas,
        Offset(
          (position.dx * width - painter.width / 2).clamp(
            0,
            width - painter.width,
          ),
          (position.dy * height - painter.height / 2).clamp(
            0,
            math.max(0.0, height - painter.height),
          ),
        ),
      );
      painter.dispose();
    }

    paint(_caption.trim(), _captionStyle(width), _captionPosition);
    for (final sticker in _stickers) {
      paint(
        sticker.emoji,
        TextStyle(fontSize: width * .16 * sticker.scale),
        sticker.position,
      );
    }
    final picture = recorder.endRecording();
    final image = await picture.toImage(width.toInt(), height);
    picture.dispose();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (bytes == null) throw StateError('Could not render text and stickers.');
    final directory = await getTemporaryDirectory();
    return File(
      '${directory.path}/stickers_${DateTime.now().microsecondsSinceEpoch}.png',
    ).writeAsBytes(
      bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
    );
  }

  Future<void> _paintImage(
    Canvas canvas,
    File file,
    Rect rect,
    BoxFit fit,
  ) async {
    final descriptor = await _imageDescriptor(file);
    try {
      final maxDimension = math
          .max(rect.width, rect.height)
          .clamp(64, 1280)
          .toDouble();
      final scale = math.min(
        1.0,
        maxDimension / math.max(descriptor.width, descriptor.height),
      );
      final codec = await descriptor.instantiateCodec(
        targetWidth: math.max(1, (descriptor.width * scale).round()),
        targetHeight: math.max(1, (descriptor.height * scale).round()),
      );
      try {
        final frame = await codec.getNextFrame();
        try {
          paintImage(
            canvas: canvas,
            rect: rect,
            image: frame.image,
            fit: fit,
            filterQuality: FilterQuality.high,
          );
        } finally {
          frame.image.dispose();
        }
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  }

  Future<File?> _renderBackground() async {
    if (_backgroundMode != 'fit') return null;
    final width = math.min(720.0, 1280 * _aspect);
    final height = (width / _aspect).round();
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final rect = Rect.fromLTWH(0, 0, width, height.toDouble());
    canvas.drawRect(rect, Paint()..color = _backgroundColor);
    if (_backgroundFile != null) {
      await _paintImage(canvas, _backgroundFile!, rect, BoxFit.cover);
    }
    final picture = recorder.endRecording();
    final image = await picture.toImage(width.toInt(), height);
    picture.dispose();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (bytes == null) throw StateError('Could not render the background.');
    final directory = await getTemporaryDirectory();
    return File(
      '${directory.path}/background_${DateTime.now().microsecondsSinceEpoch}.png',
    ).writeAsBytes(
      bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
    );
  }

  Future<void> _export() async {
    if (_busy || !_ready) return;
    if (_seeking || _trimming) {
      _show('Wait for the current clip to load.');
      return;
    }
    setState(() => _busy = true);
    File? stickers;
    File? background;
    try {
      await _pause();
      stickers = await _renderStickers();
      background = await _renderBackground();
      final delayMs = _musicDelayMs;
      final includeMusic =
          _musicFile != null && _musicVolume > 0 && delayMs < _outputDurationMs;
      final output = await VideoEditService().exportEdits(
        timeline: _timeline,
        canvasAspectRatio: _aspect,
        backgroundScale: _backgroundScale,
        overlayFile: _overlayType == 'video' ? _overlayFile : null,
        overlayType: _overlayType == 'video' ? 'video' : null,
        overlayDurationMs: _overlayPlayer?.value.duration.inMilliseconds,
        overlayX: _overlayPosition.dx,
        overlayY: _overlayPosition.dy,
        overlayScale: _overlayScale,
        speed: _speed,
        originalVolume: _audibleVolume,
        musicVolume: _musicVolume,
        musicFile: includeMusic ? _musicFile : null,
        musicTrimStartMs: _musicTrim?.startMs ?? 0,
        musicTrimEndMs: _musicTrim?.endMs,
        musicDelayMs: delayMs,
        stickerFile: stickers,
        backgroundFile: background,
        colorMatrix: _filters[_filter],
      );
      if (mounted) {
        final musicCredit = includeMusic ? _musicCredit : null;
        final creditMarker = musicCredit?.indexOf(' (Jamendo,') ?? -1;
        _close(
          VideoEditorResult(
            output,
            audioTrackName: includeMusic
                ? creditMarker >= 0
                      ? musicCredit!.substring(0, creditMarker)
                      : _musicTitle
                : null,
            musicCredit: musicCredit,
            keepsOriginalSound: _audibleVolume > 0,
          ),
        );
      } else {
        await _delete(output);
      }
    } catch (error) {
      _lastExportError = error is PlatformException
          ? error.message ??
                'Could not render the video. Check your clips and retry.'
          : error is StateError
          ? error.message
          : 'Could not export edits. Check your clips and retry.';
      if (mounted) {
        setState(() => _busy = false);
        debugPrint('Editor export failed: $error');
        // Embedded upload shows this once through exportForUpload;
        // showing it here too would hide it behind the progress overlay.
        if (!widget.embedded) _show(_lastExportError!);
      }
    } finally {
      if (stickers != null) await _delete(stickers);
      if (background != null && background.path != _backgroundFile?.path) {
        await _delete(background);
      }
    }
  }

  void _show(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Widget _dragLayer(
    Offset position,
    Size size,
    double width,
    double height,
    Widget child,
    ValueChanged<Offset> onMove,
  ) {
    final left = (position.dx * size.width - width / 2).clamp(
      0.0,
      math.max(0.0, size.width - width),
    );
    final top = (position.dy * size.height - height / 2).clamp(
      0.0,
      math.max(0.0, size.height - height),
    );
    return Positioned(
      left: left.toDouble(),
      top: top.toDouble(),
      width: width,
      height: height,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onPanUpdate: _busy
            ? null
            : (event) => onMove(
                Offset(
                  (position.dx + event.delta.dx / size.width).clamp(0, 1),
                  (position.dy + event.delta.dy / size.height).clamp(0, 1),
                ),
              ),
        child: child,
      ),
    );
  }

  Widget _captionLayer(Size size) {
    final style = _captionStyle(size.width);
    final painter = TextPainter(
      text: TextSpan(text: _caption.trim(), style: style),
      textDirection: TextDirection.ltr,
      textAlign: TextAlign.center,
    )..layout(maxWidth: size.width * .94);
    final widget = _dragLayer(
      _captionPosition,
      size,
      painter.width,
      painter.height,
      Text(
        _caption.trim(),
        style: style,
        textAlign: TextAlign.center,
        textScaler: TextScaler.noScaling,
      ),
      (position) => setState(() => _captionPosition = position),
    );
    painter.dispose();
    return widget;
  }

  Widget _preview() {
    if (!_ready) {
      return SizedBox(
        height: 220,
        child: Center(
          child: _previewError == null
              ? const CircularProgressIndicator()
              : Text(_previewError!),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxHeight = (MediaQuery.sizeOf(context).height * .4).clamp(
          210.0,
          380.0,
        );
        final width = math.min(constraints.maxWidth, maxHeight * _aspect);
        final size = Size(width, width / _aspect);
        final matrix = _filters[_filter];
        final base = Transform.scale(
          scale: _backgroundMode == 'fit' ? _backgroundScale : 1,
          child: FittedBox(
            fit: _backgroundMode == 'fit' ? BoxFit.contain : BoxFit.cover,
            clipBehavior: Clip.hardEdge,
            child: SizedBox.fromSize(
              size: _player.value.size,
              child: VideoPlayer(_player),
            ),
          ),
        );
        final overlayWidth = width * _overlayScale;
        final overlayHeight = math.min(
          size.height,
          overlayWidth / _overlayAspect,
        );
        return Center(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: SizedBox.fromSize(
              size: size,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (_backgroundMode == 'fit')
                    _backgroundFile != null
                        ? ColoredBox(
                            color: _backgroundColor,
                            child: Image.file(
                              _backgroundFile!,
                              fit: BoxFit.cover,
                              errorBuilder: (_, _, _) =>
                                  ColoredBox(color: _backgroundColor),
                            ),
                          )
                        : ColoredBox(color: _backgroundColor),
                  ValueListenableBuilder<double>(
                    valueListenable: _transitionProgress,
                    builder: (context, progress, child) {
                      final type = _segments[_currentSegment].transition;
                      var result = child!;
                      if (progress < 1 && type == 'fade') {
                        result = Opacity(opacity: progress, child: result);
                      } else if (progress < 1 && type == 'zoom') {
                        result = Transform.scale(
                          scale: 1.25 - 0.25 * progress,
                          child: result,
                        );
                      } else if (progress < 1 && type == 'slide') {
                        result = Transform.translate(
                          offset: Offset((1 - progress) * width * 0.35, 0),
                          child: result,
                        );
                      }
                      return result;
                    },
                    child: matrix == null
                        ? base
                        : ColorFiltered(
                            colorFilter: ColorFilter.matrix(matrix),
                            child: base,
                          ),
                  ),
                  if (_overlayFile != null)
                    _dragLayer(
                      _overlayPosition,
                      size,
                      overlayWidth,
                      overlayHeight,
                      _overlayType == 'video' && _overlayPlayer != null
                          ? VideoPlayer(_overlayPlayer!)
                          : Image.file(_overlayFile!, fit: BoxFit.contain),
                      (position) => setState(() => _overlayPosition = position),
                    ),
                  if (_caption.trim().isNotEmpty) _captionLayer(size),
                  for (var i = 0; i < _stickers.length; i++)
                    _dragLayer(
                      _stickers[i].position,
                      size,
                      width * .24 * _stickers[i].scale,
                      width * .21 * _stickers[i].scale,
                      GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onTap: () => setState(() => _selectedSticker = i),
                        child: Container(
                          decoration: _selectedSticker == i
                              ? BoxDecoration(
                                  border: Border.all(
                                    color: Colors.white70,
                                    width: 1.5,
                                  ),
                                  borderRadius: BorderRadius.circular(10),
                                )
                              : null,
                          child: Center(
                            child: Text(
                              _stickers[i].emoji,
                              textScaler: TextScaler.noScaling,
                              style: TextStyle(
                                fontSize: width * .16 * _stickers[i].scale,
                              ),
                            ),
                          ),
                        ),
                      ),
                      (position) => setState(() {
                        _selectedSticker = i;
                        _stickers[i].position = position;
                      }),
                    ),
                  Positioned(
                    top: 6,
                    right: 6,
                    child: ValueListenableBuilder(
                      valueListenable: _player,
                      builder: (context, value, _) => IconButton.filledTonal(
                        tooltip: value.isPlaying
                            ? 'Pause preview'
                            : 'Play preview',
                        onPressed: _busy || _seeking
                            ? null
                            : (value.isPlaying ? _pause : _play),
                        icon: Icon(
                          value.isPlaying ? Icons.pause : Icons.play_arrow,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  String _time(double seconds) {
    final duration = Duration(milliseconds: (seconds * 1000).round());
    return '${duration.inMinutes}:${(duration.inSeconds % 60).toString().padLeft(2, '0')}';
  }

  double _clipWidth(VideoClip clip) => (clip.lengthMs / 60).clamp(90, 180);

  void _revealCurrentClip() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_stripController.hasClients) return;
      final position = _stripController.position;
      final start = _segments
          .take(_currentSegment)
          .fold<double>(0, (offset, clip) => offset + _clipWidth(clip) + 48);
      final end = start + _clipWidth(_segments[_currentSegment]);
      if (start >= position.pixels &&
          end <= position.pixels + position.viewportDimension) {
        return;
      }
      final target = (start + end - position.viewportDimension) / 2;
      unawaited(
        _stripController.animateTo(
          target.clamp(0, position.maxScrollExtent),
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        ),
      );
    });
  }

  void _scrub(double value) {
    setState(() => _scrubMs = value);
    final target = _timeline.locate(value.round());
    // Avoid stacking decoder seeks. Load a different file on release.
    if (_scrubSeek != null || _segments[target.index].path != _playerPath) {
      return;
    }
    _scrubSeek = _player
        .seekTo(Duration(milliseconds: target.sourceMs))
        .catchError((Object e) => debugPrint('Scrub preview: $e'))
        .whenComplete(() => _scrubSeek = null);
  }

  Widget _timelinePanel(bool editable) {
    final index = _currentSegment;
    final clip = _segments[index];
    final total = _timeline.lengthMs;
    final accent = Theme.of(context).colorScheme.primary;
    Widget action(IconData icon, String label, VoidCallback? onTap) => Expanded(
      child: TextButton(
        style: TextButton.styleFrom(
          padding: const EdgeInsets.symmetric(vertical: 7),
        ),
        onPressed: editable ? onTap : null,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 19),
            const SizedBox(height: 3),
            FittedBox(child: Text(label, style: const TextStyle(fontSize: 12))),
          ],
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: ValueListenableBuilder(
                valueListenable: _player,
                builder: (context, value, _) {
                  final position =
                      _scrubMs ??
                      _timeline
                          .positionMs(index, value.position.inMilliseconds)
                          .toDouble();
                  return Text(
                    '${_time(position / 1000 / _speed)} / ${_time(total / 1000 / _speed)}',
                    style: const TextStyle(
                      fontFeatures: [ui.FontFeature.tabularFigures()],
                    ),
                  );
                },
              ),
            ),
            IconButton(
              tooltip: 'Undo clip edit',
              icon: const Icon(Icons.undo_rounded),
              onPressed: editable && _undo.isNotEmpty
                  ? () => _history(redo: false)
                  : null,
            ),
            IconButton(
              tooltip: 'Redo clip edit',
              icon: const Icon(Icons.redo_rounded),
              onPressed: editable && _redo.isNotEmpty
                  ? () => _history(redo: true)
                  : null,
            ),
            FilledButton.icon(
              onPressed: editable ? _addClip : null,
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Add clip'),
            ),
          ],
        ),
        ValueListenableBuilder(
          valueListenable: _player,
          builder: (context, value, _) => Slider(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
            max: total.toDouble(),
            value:
                _scrubMs ??
                _timeline
                    .positionMs(index, value.position.inMilliseconds)
                    .toDouble(),
            onChangeStart: editable ? (_) => unawaited(_pause()) : null,
            onChanged: editable ? _scrub : null,
            onChangeEnd: editable
                ? (v) {
                    final target = _timeline.locate(v.round());
                    setState(() => _scrubMs = null);
                    unawaited(
                      _seekToSegment(
                        target.index,
                        sourceMs: target.sourceMs,
                        play: false,
                      ),
                    );
                  }
                : null,
          ),
        ),
        SizedBox(
          height: 68,
          child: ListView.separated(
            controller: _stripController,
            scrollDirection: Axis.horizontal,
            itemCount: _segments.length,
            separatorBuilder: (_, i) => SizedBox(
              width: 48,
              child: IconButton(
                tooltip: 'Transition to clip ${i + 2}',
                onPressed: editable ? () => _showTransitionPicker(i + 1) : null,
                icon: Icon(
                  _segments[i + 1].transition == 'none'
                      ? Icons.swap_horiz_rounded
                      : Icons.auto_awesome_rounded,
                  size: 19,
                ),
              ),
            ),
            itemBuilder: (context, i) {
              final item = _segments[i];
              final thumbnail = _thumbnails[(item.path, item.startMs)];
              return Semantics(
                selected: index == i,
                button: true,
                child: InkWell(
                  onTap: editable ? () => _seekToSegment(i, play: false) : null,
                  child: Container(
                    width: _clipWidth(item),
                    decoration: BoxDecoration(
                      color: const Color(0xff25304c),
                      borderRadius: BorderRadius.circular(9),
                      border: Border.all(
                        color: index == i ? accent : Colors.white24,
                        width: 2,
                      ),
                      image: thumbnail == null
                          ? null
                          : DecorationImage(
                              image: MemoryImage(thumbnail),
                              fit: BoxFit.cover,
                              colorFilter: const ColorFilter.mode(
                                Colors.black38,
                                BlendMode.darken,
                              ),
                            ),
                    ),
                    child: Stack(
                      children: [
                        if (index == i)
                          Positioned.fill(
                            child: ValueListenableBuilder(
                              valueListenable: _player,
                              builder: (context, value, _) {
                                final fraction =
                                    ((value.position.inMilliseconds -
                                                item.startMs) /
                                            item.lengthMs)
                                        .clamp(0.0, 1.0);
                                return Align(
                                  alignment: Alignment(fraction * 2 - 1, 0),
                                  child: const ColoredBox(
                                    color: Colors.white,
                                    child: SizedBox(
                                      width: 2,
                                      height: double.infinity,
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        Positioned(
                          bottom: 6,
                          left: 6,
                          child: Text(
                            '${i + 1} · ${(item.lengthMs / 1000 / _speed).toStringAsFixed(1)}s',
                            style: const TextStyle(
                              fontSize: 12,
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                              shadows: [
                                Shadow(blurRadius: 4, color: Colors.black),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        _toolBar(),
        if (_tool == 'trim') ...[
          Row(
            children: [
              action(Icons.content_cut, 'Split', _splitAtPlayhead),
              action(
                Icons.copy_rounded,
                'Duplicate',
                () => _apply(_timeline.duplicate(index), index + 1),
              ),
              action(
                Icons.arrow_back,
                'Left',
                index == 0
                    ? null
                    : () => _apply(_timeline.move(index, index - 1), index - 1),
              ),
              action(
                Icons.arrow_forward,
                'Right',
                index + 1 == _segments.length
                    ? null
                    : () => _apply(_timeline.move(index, index + 1), index + 1),
              ),
              action(
                Icons.delete_outline,
                'Delete',
                _segments.length == 1
                    ? null
                    : () => _apply(
                        _timeline.remove(index),
                        math.min(index, _segments.length - 2),
                      ),
              ),
            ],
          ),
          Text(
            'Trim clip ${index + 1} of ${_segments.length}  ·  '
            '${(clip.startMs / 1000).toStringAsFixed(1)} – ${(clip.endMs / 1000).toStringAsFixed(1)} s',
          ),
          RangeSlider(
            max: clip.durationMs.toDouble(),
            values: RangeValues(clip.startMs.toDouble(), clip.endMs.toDouble()),
            onChangeStart: editable
                ? (_) {
                    _snapshot();
                    _trimming = true;
                    unawaited(_pause());
                  }
                : null,
            onChanged: editable
                ? (v) {
                    final start = v.start.round(), end = v.end.round();
                    if (end - start < math.min(300, clip.durationMs)) return;
                    setState(
                      () => _timeline = _timeline.replace(
                        index,
                        clip.copyWith(startMs: start, endMs: end),
                      ),
                    );
                  }
                : null,
            onChangeEnd: editable
                ? (_) {
                    _trimming = false;
                    unawaited(_loadThumbnails());
                    unawaited(_seekToSegment(index, play: false));
                  }
                : null,
          ),
        ],
      ],
    );
  }

  static const _toolForSection = <String, String>{
    'Choose your music · trim & delay': 'music',
    'Text': 'text',
    'Stickers': 'sticker',
    'Filters': 'filter',
    'Speed': 'speed',
    'Aspect ratio': 'ratio',
    'Background': 'background',
    'Image or video overlay': 'overlay',
  };

  Widget _section(String title, List<Widget> children) {
    // Timeline is always visible; other sections are tool panels
    // that open one at a time from the tool bar.
    if (_toolForSection[title] != _tool) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 6),
          ...children,
        ],
      ),
    );
  }

  Widget _toolBar() {
    const tools = <(String, IconData, String)>[
      ('trim', Icons.content_cut_rounded, 'Clips'),
      ('background', Icons.wallpaper_rounded, 'Background'),
      ('music', Icons.music_note_rounded, 'Music'),
      ('text', Icons.text_fields_rounded, 'Text'),
      ('sticker', Icons.emoji_emotions_rounded, 'Sticker'),
      ('filter', Icons.auto_fix_high_rounded, 'Filter'),
      ('speed', Icons.speed_rounded, 'Speed'),
      ('ratio', Icons.aspect_ratio_rounded, 'Ratio'),
      ('overlay', Icons.layers_rounded, 'Overlay'),
    ];
    final accent = Theme.of(context).colorScheme.primary;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: .05),
        borderRadius: BorderRadius.circular(12),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final (id, icon, label) in tools)
              Semantics(
                selected: id == _tool,
                child: TextButton(
                  style: TextButton.styleFrom(
                    minimumSize: const Size(64, 54),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    foregroundColor: id == _tool ? accent : Colors.white70,
                    backgroundColor: id == _tool
                        ? accent.withValues(alpha: .15)
                        : null,
                  ),
                  onPressed: () => setState(() => _tool = id),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, size: 20),
                      const SizedBox(height: 2),
                      Text(label, style: const TextStyle(fontSize: 11)),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  void _checkMusicPreview() {
    final value = _musicPlayer?.value;
    final trim = _musicTrim;
    if (!mounted || value == null || trim == null) {
      return;
    }
    final atEnd =
        value.isCompleted || value.position.inMilliseconds >= trim.endMs;
    if (_musicPreviewPlaying && (atEnd || value.hasError)) {
      unawaited(_stopMusicPreview());
    } else if (atEnd &&
        value.isPlaying &&
        _player.value.isPlaying &&
        !_seeking &&
        !_busy &&
        !_trimming) {
      // The audio position can advance before the next video position event.
      unawaited(_syncMusicToVideo());
    }
  }

  Future<void> _stopMusicPreview() async {
    if (mounted && _musicPreviewPlaying) {
      setState(() => _musicPreviewPlaying = false);
    }
    await _musicPlayer?.pause();
  }

  Future<void> _toggleMusicPreview() async {
    final player = _musicPlayer;
    final trim = _musicTrim;
    if (player == null || trim == null) return;
    if (_musicPreviewPlaying) {
      await _stopMusicPreview();
      return;
    }
    await _pause();
    if (!mounted || player != _musicPlayer) return;
    try {
      await player.seekTo(Duration(milliseconds: trim.startMs));
      if (!mounted ||
          player != _musicPlayer ||
          _busy ||
          _player.value.isPlaying) {
        return;
      }
      setState(() => _musicPreviewPlaying = true);
      await player.play();
    } on PlatformException {
      if (!mounted || player != _musicPlayer) return;
      setState(() => _musicPreviewPlaying = false);
      _show('Could not preview the music. Choose the audio file again.');
    }
  }

  Widget _volume(String label, double value, ValueChanged<double>? onChanged) =>
      Row(
        children: [
          SizedBox(width: 102, child: Text(label)),
          Expanded(
            child: Slider(
              value: value,
              onChanged: onChanged,
              label: '${(value * 100).round()}%',
            ),
          ),
          Text('${(value * 100).round()}%'),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final editable = _ready && !_busy && !_seeking;
    final content = <Widget>[
      _preview(),
      if (_ready) _timelinePanel(editable),
      _section('Choose your music · trim & delay', [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Mute original sound'),
          value: _muted,
          onChanged: !editable
              ? null
              : (muted) {
                  setState(() => _muted = muted);
                  _player.setVolume(_audibleVolume);
                },
        ),
        _volume(
          'Video volume',
          _originalVolume,
          !editable || _muted
              ? null
              : (volume) {
                  setState(() => _originalVolume = volume);
                  _player.setVolume(volume);
                },
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: editable ? () => _pickMusic(source: 'jamendo') : null,
              icon: const Icon(Icons.library_music_outlined),
              label: const Text('LinkUp Audio'),
            ),
            OutlinedButton.icon(
              onPressed: editable ? () => _pickMusic(source: 'jiosaavn') : null,
              icon: const Icon(Icons.music_note_rounded),
              label: const Text('LinkUp Music'),
            ),
            OutlinedButton.icon(
              onPressed: editable ? () => _pickMusic(source: 'device') : null,
              icon: const Icon(Icons.folder_open),
              label: const Text('From device'),
            ),
          ],
        ),
        if (_musicTitle != null) ...[
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: IconButton.filled(
              tooltip: _musicPreviewPlaying ? 'Pause music' : 'Play music',
              onPressed: editable ? _toggleMusicPreview : null,
              icon: Icon(
                _musicPreviewPlaying
                    ? Icons.pause_rounded
                    : Icons.play_arrow_rounded,
              ),
            ),
            title: Text(_musicTitle!),
            subtitle: const Text('Tap play to hear the added music'),
            trailing: IconButton(
              tooltip: 'Remove music',
              onPressed: editable ? _removeMusic : null,
              icon: const Icon(Icons.close),
            ),
          ),
          _volume(
            'Music volume',
            _musicVolume,
            !editable
                ? null
                : (volume) {
                    setState(() => _musicVolume = volume);
                    _musicPlayer?.setVolume(volume);
                  },
          ),
        ],
        // Trim audio and delay are right here on the main
        // screen, under Choose your music. No separate screen
        // or sheet to open.
        const SizedBox(height: 10),
        Row(
          children: [
            const Icon(Icons.content_cut_rounded, size: 17),
            const SizedBox(width: 6),
            const Text(
              'Trim audio',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            const Spacer(),
            Text(
              _musicTitle == null
                  ? 'Choose music first'
                  : '${_time(_musicTrimStart)} – ${_time(_musicTrimEndValue)}'
                        ' of ${_time(_musicDuration)}',
              style: const TextStyle(fontSize: 12, color: Colors.white70),
            ),
          ],
        ),
        RangeSlider(
          values: RangeValues(
            _musicDuration <= 0
                ? 0
                : _musicTrimStart.clamp(0, _musicDuration).toDouble(),
            _musicDuration <= 0 ? 1 : _musicTrimEndValue,
          ),
          max: _musicDuration <= 0 ? 1 : _musicDuration,
          labels: RangeLabels(
            _time(_musicTrimStart),
            _time(_musicTrimEndValue),
          ),
          onChangeStart: _musicPreviewPlaying
              ? (_) => _stopMusicPreview()
              : null,
          onChanged: !editable || _musicTrim == null
              ? null
              : (values) => setState(() {
                  _musicTrim = _musicTrim!.select(
                    (values.start * 1000).round(),
                    (values.end * 1000).round(),
                  );
                }),
          onChangeEnd: !editable || _musicTitle == null
              ? null
              : (_) => _syncMusicToVideo(),
        ),
        Row(
          children: [
            const Icon(Icons.timer_outlined, size: 17),
            const SizedBox(width: 6),
            const Text(
              'Music delay',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            const Spacer(),
            Text(
              _musicDelay == 0
                  ? 'Starts immediately'
                  : 'Starts after ${_musicDelay.toStringAsFixed(1)}s',
              style: const TextStyle(fontSize: 12, color: Colors.white70),
            ),
          ],
        ),
        Slider(
          value: _musicDelay,
          max: 10,
          divisions: 20,
          label: '${_musicDelay.toStringAsFixed(1)}s',
          onChanged: !editable || _musicTitle == null
              ? null
              : (value) => setState(() => _musicDelay = value),
          onChangeEnd: !editable || _musicTitle == null
              ? null
              : (_) => _syncMusicToVideo(),
        ),
        if (_ready && _musicTrim != null && _musicDelayMs >= _outputDurationMs)
          const Text(
            'The music starts after the video ends. Reduce the delay to hear it.',
            style: TextStyle(color: Colors.amber),
          ),
        const Text(
          'Drag Trim audio to choose which part of the song plays. '
          'Music delay starts the song a few seconds into the video.',
          style: TextStyle(fontSize: 12, color: Colors.white60),
        ),
      ]),
      _section('Text', [
        TextFormField(
          key: ValueKey(_ready),
          initialValue: _caption,
          maxLength: 120,
          enabled: editable,
          decoration: const InputDecoration(labelText: 'Text on video'),
          onChanged: (value) => setState(() => _caption = value),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final font in ['Sans', 'Serif', 'Mono'])
              ChoiceChip(
                label: Text(font),
                selected: _font == font,
                onSelected: !editable
                    ? null
                    : (_) => setState(() => _font = font),
              ),
            for (final color in [
              Colors.white,
              Colors.yellow,
              Colors.pinkAccent,
              Colors.cyanAccent,
            ])
              ChoiceChip(
                label: CircleAvatar(backgroundColor: color, radius: 8),
                tooltip: 'Text color ${color.toARGB32().toRadixString(16)}',
                selected: _captionColor == color,
                onSelected: !editable
                    ? null
                    : (_) => setState(() => _captionColor = color),
              ),
          ],
        ),
        if (_caption.isNotEmpty)
          const Text('Drag the text on the preview to move it.'),
      ]),
      _section('Stickers', [
        const Text(
          'Tap an emoji to add it. Drag stickers on the preview to move them.',
          style: TextStyle(fontSize: 12, color: Colors.white60),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            for (final emoji in const [
              '😀',
              '😂',
              '🤣',
              '😍',
              '🥰',
              '😎',
              '🤩',
              '😭',
              '😱',
              '🥳',
              '😴',
              '🤔',
              '👍',
              '👏',
              '🙏',
              '💪',
              '❤️',
              '🔥',
              '✨',
              '⭐',
              '🎉',
              '🎂',
              '🎁',
              '🌹',
              '🍕',
              '🍔',
              '☕',
              '⚽',
              '🏏',
              '🎮',
              '🎵',
              '🎬',
              '📸',
              '🚗',
              '✈️',
              '🏠',
              '🌙',
              '☀️',
              '🌈',
              '💯',
              '👑',
              '💎',
              '🦋',
              '🐱',
              '🐶',
              '🌸',
              '🍓',
              '⚡',
            ])
              InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: !editable || _stickers.length >= 12
                    ? null
                    : () => setState(() {
                        _stickers.add(
                          _Sticker(
                            emoji,
                            Offset(
                              .3 + (_stickers.length % 5) * .1,
                              .35 + (_stickers.length % 4) * .12,
                            ),
                          ),
                        );
                        _selectedSticker = _stickers.length - 1;
                      }),
                child: Container(
                  width: 44,
                  height: 44,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: .06),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(emoji, style: const TextStyle(fontSize: 24)),
                ),
              ),
          ],
        ),
        if (_selectedSticker != null &&
            _selectedSticker! < _stickers.length) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              Text(
                _stickers[_selectedSticker!].emoji,
                style: const TextStyle(fontSize: 22),
              ),
              const SizedBox(width: 8),
              const Text('Size'),
              Expanded(
                child: Slider(
                  value: _stickers[_selectedSticker!].scale,
                  min: .4,
                  max: 2.5,
                  onChanged: !editable
                      ? null
                      : (value) => setState(
                          () => _stickers[_selectedSticker!].scale = value,
                        ),
                ),
              ),
              IconButton(
                tooltip: 'Remove sticker',
                onPressed: !editable
                    ? null
                    : () => setState(() {
                        _stickers.removeAt(_selectedSticker!);
                        _selectedSticker = _stickers.isEmpty
                            ? null
                            : _stickers.length - 1;
                      }),
                icon: const Icon(Icons.delete_outline_rounded),
              ),
            ],
          ),
        ],
        if (_stickers.isNotEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: !editable
                  ? null
                  : () => setState(() {
                      _stickers.clear();
                      _selectedSticker = null;
                    }),
              icon: const Icon(Icons.clear_all_rounded, size: 18),
              label: const Text('Remove all stickers'),
            ),
          ),
      ]),
      _section('Filters', [
        Wrap(
          spacing: 8,
          children: [
            for (final filter in _filters.keys)
              ChoiceChip(
                label: Text(filter),
                selected: _filter == filter,
                onSelected: !editable
                    ? null
                    : (_) => setState(() => _filter = filter),
              ),
          ],
        ),
      ]),
      _section('Speed', [
        Wrap(
          spacing: 8,
          children: [
            for (final speed in [0.5, 1.0, 1.5, 2.0])
              ChoiceChip(
                label: Text(
                  '${speed.toStringAsFixed(speed % 1 == 0 ? 0 : 1)}×',
                ),
                selected: _speed == speed,
                onSelected: !editable
                    ? null
                    : (_) async {
                        setState(() => _speed = speed);
                        await _player.setPlaybackSpeed(speed);
                        await _seekToSegment(0, play: _player.value.isPlaying);
                      },
              ),
          ],
        ),
      ]),
      _section('Aspect ratio', [
        Wrap(
          spacing: 8,
          children: [
            for (final (name, crop) in _cropRatios)
              ChoiceChip(
                label: Text(name),
                selected: _crop == crop,
                onSelected: !editable
                    ? null
                    : (_) => setState(() => _crop = crop),
              ),
          ],
        ),
      ]),
      _section('Background', [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ChoiceChip(
              label: const Text('Fill frame'),
              selected: _backgroundMode == 'fill',
              onSelected: !editable ? null : (_) => _setBackgroundMode('fill'),
            ),
            ChoiceChip(
              label: const Text('Fit with background'),
              selected: _backgroundMode == 'fit',
              onSelected: !editable ? null : (_) => _setBackgroundMode('fit'),
            ),
          ],
        ),
        if (_backgroundMode == 'fit') ...[
          Row(
            children: [
              const Text('Video size'),
              Expanded(
                child: Slider(
                  min: .4,
                  max: 1,
                  divisions: 60,
                  value: _backgroundScale,
                  onChanged: editable
                      ? (v) => setState(() => _backgroundScale = v)
                      : null,
                ),
              ),
              Text('${(_backgroundScale * 100).round()}%'),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final color in [
                Colors.black,
                Colors.white,
                const Color(0xFF081226),
                const Color(0xFF7F1D3A),
                const Color(0xFF14532D),
              ])
                ChoiceChip(
                  label: CircleAvatar(backgroundColor: color, radius: 9),
                  selected:
                      _backgroundFile == null && _backgroundColor == color,
                  onSelected: !editable
                      ? null
                      : (_) {
                          setState(() {
                            _backgroundColor = color;
                            _backgroundFile = null;
                          });
                          _setBackgroundMode('fit');
                        },
                ),
              OutlinedButton.icon(
                onPressed: editable
                    ? () => _pickBackgroundImage(pixabay: true)
                    : null,
                icon: const Icon(Icons.image_search_rounded, size: 17),
                label: const Text('LinkUp Image background'),
              ),
              OutlinedButton.icon(
                onPressed: editable
                    ? () => _pickBackgroundImage(pixabay: false)
                    : null,
                icon: const Icon(Icons.photo_library_outlined, size: 17),
                label: const Text('Device image'),
              ),
              if (_backgroundFile != null)
                IconButton(
                  tooltip: 'Remove background image',
                  onPressed: !editable
                      ? null
                      : () => setState(() => _backgroundFile = null),
                  icon: const Icon(Icons.delete_outline),
                ),
            ],
          ),
          const Text(
            'Resize the video to reveal more of your background.',
            style: TextStyle(fontSize: 12, color: Colors.white60),
          ),
        ],
      ]),
      _section('Image or video overlay', [
        Wrap(
          spacing: 8,
          children: [
            OutlinedButton(
              onPressed: editable ? () => _pickOverlay(false) : null,
              child: const Text('Add image'),
            ),
            OutlinedButton(
              onPressed: editable ? () => _pickOverlay(true) : null,
              child: const Text('Add video'),
            ),
            OutlinedButton.icon(
              onPressed: editable ? _pickPixabayOverlay : null,
              icon: const Icon(Icons.image_search_rounded, size: 17),
              label: const Text('LinkUp Image'),
            ),
            if (_overlayFile != null)
              IconButton(
                tooltip: 'Remove overlay',
                onPressed: !editable
                    ? null
                    : () {
                        final controller = _overlayPlayer;
                        setState(() {
                          _overlayPlayer = null;
                          _overlayFile = null;
                          _overlayType = null;
                        });
                        unawaited(controller?.dispose());
                      },
                icon: const Icon(Icons.delete_outline),
              ),
          ],
        ),
        if (_overlayFile != null)
          Slider(
            value: _overlayScale,
            min: .12,
            max: .5,
            onChanged: !editable
                ? null
                : (value) => setState(() => _overlayScale = value),
          ),
      ]),
    ];
    if (widget.embedded) {
      // Main upload screen: everything inline, one scroll, no
      // separate editor screen and no extra button to tap.
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: content,
      );
    }
    return PopScope<VideoEditorResult>(
      canPop: _allowPop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_back());
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF111125),
        appBar: AppBar(title: const Text('Edit video')),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
          children: content,
        ),
        bottomNavigationBar: SafeArea(
          minimum: const EdgeInsets.fromLTRB(16, 8, 16, 10),
          child: FilledButton.icon(
            onPressed: editable ? _export : null,
            icon: _busy
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.check),
            label: const Text('Use edited video · Medium quality'),
          ),
        ),
      ),
    );
  }
}
