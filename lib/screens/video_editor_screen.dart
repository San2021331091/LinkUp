import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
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

  late final VideoPlayerController _player;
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
  String? _previewError;
  RangeValues _trim = const RangeValues(0, 1);
  // CapCut-style split segments inside the trim range, exported in order.
  List<RangeValues> _segments = const [];
  // Transition into each segment (parallel to _segments):
  // 'none', 'fade', 'zoom', or 'slide'. Index 0 is ignored on export.
  List<String> _transitions = const [];
  int _selectedSegment = 0;
  int _currentSegment = 0;
  final Map<int, Uint8List> _thumbnails = {};
  double? _crop = 9 / 16;
  double _speed = 1;
  double _originalVolume = 1;
  double _musicVolume = .65;
  // Trim audio + delay live on the editor main screen (Sound section),
  // not in a separate sheet: which part of the song plays, and how
  // many seconds into the video it starts.
  double _musicTrimStart = 0;
  double? _musicTrimEnd;
  double _musicDelay = 0;
  bool _muted = false;
  String _filter = 'Normal';
  String _caption = '';
  String _font = 'Sans';
  Color _captionColor = Colors.white;
  String _emoji = '';
  Offset _captionPosition = const Offset(.5, .2);
  Offset _emojiPosition = const Offset(.5, .7);
  Offset _overlayPosition = const Offset(.72, .72);
  double _overlayScale = .26;
  // Background: 'fill' crops to fill the frame (default); 'fit' shows
  // the whole video over a color or image background.
  String _backgroundMode = 'fill';
  Color _backgroundColor = Colors.black;
  File? _backgroundFile;
  // CapCut-style tool bar: preview and timeline stay on top, one
  // tool panel opens at a time instead of every section stacked.
  String _tool = 'trim';
  bool _musicPreviewPlaying = false;
  // Transition preview: 0 to 1 over the first 400 ms of a clip,
  // matching what export renders.
  final ValueNotifier<double> _transitionProgress = ValueNotifier(1);
  Timer? _transitionTimer;

  double get _duration => _player.value.duration.inMilliseconds / 1000;
  double get _aspect => (_crop ?? _player.value.aspectRatio).clamp(.2, 5);
  double get _audibleVolume => _muted ? 0 : _originalVolume;
  double get _musicDuration =>
      (_musicPlayer?.value.duration.inMilliseconds ?? 0) / 1000;
  double get _musicTrimEndValue =>
      (_musicTrimEnd ?? _musicDuration).clamp(0, _musicDuration).toDouble();
  double get _musicTrimLength =>
      math.max(0.1, _musicTrimEndValue - _musicTrimStart); 

  @override
  void initState() {
    super.initState();
    _player = VideoPlayerController.file(
      widget.videoFile,
      videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
    )..addListener(_checkTrim);
    unawaited(_initialize());
  }

  Future<void> _initialize() async {
    try {
      await _player.initialize();
      if (_duration <= 0) {
        throw StateError('This video has no playable duration.');
      }
      if (!mounted) return;
      _restoreDraft();
      await _player.setVolume(_audibleVolume);
      await _player.setPlaybackSpeed(_speed);
      await _seekToStart();
      if (_overlayFile != null && _overlayType == 'video') {
        await _setOverlay(_overlayFile!, true);
      }
      if (_musicFile != null) {
        await _setMusic(
          _musicFile!,
          _musicTitle ?? 'Music',
          credit: _musicCredit,
          owned: false,
          keepTrimAndDelay: true,
        );
      }
      if (!mounted) return;
      setState(() => _ready = true);
      unawaited(_loadThumbnails());
      await _play();
    } catch (error) {
      if (mounted) {
        setState(() => _previewError = 'Could not preview this video: $error');
      }
    }
  }

  void _restoreDraft() {
    final draft = widget.draft;
    final settings = draft?.settings ?? const <String, dynamic>{};
    double number(String key, double fallback) =>
        (settings[key] as num?)?.toDouble() ?? fallback;
    Offset position(String key, Offset fallback) =>
        Offset(number('${key}X', fallback.dx), number('${key}Y', fallback.dy));
    final start = number('start', 0).clamp(0.0, _duration);
    final end = number('end', _duration).clamp(start, _duration);
    _trim = RangeValues(start, end);
    final savedSegments = settings['segments'];
    _segments = savedSegments is List
        ? savedSegments
              .whereType<List>()
              .map(
                (pair) => RangeValues(
                  (pair[0] as num).toDouble().clamp(0.0, _duration),
                  (pair[1] as num).toDouble().clamp(0.0, _duration),
                ),
              )
              .where((segment) => segment.end > segment.start)
              .toList()
        : [_trim];
    if (_segments.isEmpty) _segments = [_trim];
    final savedTransitions = settings['transitions'];
    _transitions = List<String>.generate(
      _segments.length,
      (i) =>
          savedTransitions is List &&
              i < savedTransitions.length &&
              savedTransitions[i] is String
          ? savedTransitions[i] as String
          : 'none',
    );
    if (draft == null) return;
    _crop = (settings['crop'] as num?)?.toDouble();
    _speed = number('speed', 1);
    _filter = settings['filter'] as String? ?? 'Normal';
    _originalVolume = number('originalVolume', 1);
    _musicVolume = number('musicVolume', .65);
    _muted = settings['muted'] == true;
    _caption = settings['caption'] as String? ?? '';
    _font = settings['font'] as String? ?? 'Sans';
    _captionColor = Color(settings['captionColor'] as int? ?? 0xffffffff);
    _emoji = settings['emoji'] as String? ?? '';
    _captionPosition = position('caption', _captionPosition);
    _emojiPosition = position('emoji', _emojiPosition);
    _overlayPosition = position('overlay', _overlayPosition);
    _overlayScale = number('overlayScale', .26);
    _backgroundMode = settings['backgroundMode'] as String? ?? 'fill';
    _backgroundColor =
        Color(settings['backgroundColor'] as int? ?? 0xff000000);
    _overlayFile = draft.asset('overlay');
    _backgroundFile = draft.asset('background');
    if (_backgroundFile != null) _backgroundMode = 'fit';
    _overlayType = settings['overlayType'] as String?;
    _musicFile = draft.asset('music');
    _musicTitle = settings['musicTitle'] as String?;
    _musicCredit = settings['musicCredit'] as String?;
    _musicTrimStart = number('musicTrimStart', 0);
    _musicTrimEnd = (settings['musicTrimEnd'] as num?)?.toDouble();
    _musicDelay = number('musicDelay', 0).clamp(0, 10).toDouble();
  }

  @override
  void dispose() {
    _transitionTimer?.cancel();
    _transitionProgress.dispose();
    _player.removeListener(_checkTrim);
    unawaited(_player.dispose());
    unawaited(_overlayPlayer?.dispose());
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

  Future<void> _play() async {
    // Restart only when playback finished the last timeline clip;
    // _segmentsEnd is a source-time value and is meaningless once
    // clips are duplicated or reordered.
    if (_player.value.isCompleted ||
        (_segments.isNotEmpty &&
            _currentSegment >= _segments.length - 1 &&
            _player.value.position.inMilliseconds >=
                (_segments.last.end * 1000).round() - 50)) {
      _currentSegment = 0;
      await _seekToStart();
    }
    await _player.play();
    await _overlayPlayer?.play();
    await _syncMusicToVideo();
  }

  // Keeps preview music inside the trim range and silent until the
  // delay has passed, matching what export renders.
  Future<void> _syncMusicToVideo() async {
    final music = _musicPlayer;
    if (music == null || _musicDuration <= 0) return;
    final start = _segments.isEmpty ? _trim.start : _segments.first.start;
    final elapsed =
        (_player.value.position.inMilliseconds / 1000 - start) / _speed;
    if (elapsed < _musicDelay) {
      await music.pause();
      await music.seekTo(
        Duration(milliseconds: (_musicTrimStart * 1000).round()),
      );
      return;
    }
    final target =
        _musicTrimStart + (elapsed - _musicDelay) % _musicTrimLength;
    final current = music.value.position.inMilliseconds / 1000;
    if ((current - target).abs() > 0.4) {
      await music.seekTo(Duration(milliseconds: (target * 1000).round()));
    }
    if (_player.value.isPlaying && !music.value.isPlaying) {
      await music.play();
    }
  }

  Future<void> _pause() async {
    await _player.pause();
    await _overlayPlayer?.pause();
    await _musicPlayer?.pause();
  }

  Future<void> _seekToStart() async {
    final start = _segments.isEmpty ? _trim.start : _segments.first.start;
    await _player.seekTo(Duration(milliseconds: (start * 1000).round()));
    await _overlayPlayer?.seekTo(Duration.zero);
    await _musicPlayer?.pause();
    await _musicPlayer?.seekTo(
      Duration(milliseconds: (_musicTrimStart * 1000).round()),
    );
  }

  void _checkTrim() {
    final value = _player.value;
    if (!_ready || _busy || _seeking || _segments.isEmpty) return;
    if (!value.isPlaying && !value.isCompleted) return;
    final position = value.position.inMilliseconds / 1000;
    // Start the music once the delay passes; loop it inside the trim.
    final music = _musicPlayer;
    if (music != null && value.isPlaying) {
      final elapsed = (position - _segments.first.start) / _speed;
      final musicPosition = music.value.position.inMilliseconds / 1000;
      if (elapsed >= _musicDelay && !music.value.isPlaying) {
        unawaited(_syncMusicToVideo());
      } else if (music.value.isPlaying &&
          musicPosition >= _musicTrimEndValue - 0.08) {
        unawaited(
          music.seekTo(
            Duration(milliseconds: (_musicTrimStart * 1000).round()),
          ),
        );
      }
    }
    // Preview follows clip order on the timeline, so reordered clips
    // play in the order they will export.
    final current = _segments[_currentSegment.clamp(0, _segments.length - 1)];
    if (position >= current.start && position < current.end - 0.05) return;
    // Do not re-derive the current clip from source position: a
    // duplicated clip shares its source range with the original, so
    // position alone always matches the first copy and the duplicate
    // would never preview. Timeline taps set _currentSegment via
    // _seekToSegment; playback advances it in order below.
    if (position >= current.end - 0.05) {
      if (_currentSegment < _segments.length - 1) {
        unawaited(_seekToSegment(_currentSegment + 1));
      } else {
        unawaited(_repeatTrim());
      }
    }
  }

  void _runTransitionPreview(int index) {
    _transitionTimer?.cancel();
    final type = index < _transitions.length ? _transitions[index] : 'none';
    if (index == 0 || type == 'none') {
      _transitionProgress.value = 1;
      return;
    }
    _transitionProgress.value = 0;
    final started = DateTime.now();
    _transitionTimer = Timer.periodic(const Duration(milliseconds: 16), (
      timer,
    ) {
      final elapsed = DateTime.now().difference(started).inMilliseconds;
      _transitionProgress.value = (elapsed / 400).clamp(0.0, 1.0);
      if (elapsed >= 400) timer.cancel();
    });
  }

  Future<void> _seekToSegment(int index) async {
    _seeking = true;
    _currentSegment = index;
    _runTransitionPreview(index);
    try {
      await _player.seekTo(
        Duration(milliseconds: (_segments[index].start * 1000).round()),
      );
      if (mounted && !_busy) await _play();
    } finally {
      _seeking = false;
    }
  }

  Future<void> _previewTransition() async {
    if (_selectedSegment <= 0 || _selectedSegment >= _segments.length) {
      return;
    }
    final previous = _segments[_selectedSegment - 1];
    _seeking = true;
    _currentSegment = _selectedSegment - 1;
    _transitionTimer?.cancel();
    _transitionProgress.value = 1;
    try {
      final start = math.max(previous.start, previous.end - 1);
      await _player.seekTo(Duration(milliseconds: (start * 1000).round()));
      if (mounted && !_busy) await _play();
    } finally {
      _seeking = false;
    }
  }

  Future<void> _showTransitionPicker(int index) async {
    if (index <= 0 || index >= _segments.length) return;
    final selected = index < _transitions.length
        ? _transitions[index]
        : 'none';
    final transition = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(title: Text('Transition')),
            for (final option in ['none', 'fade', 'zoom', 'slide'])
              ListTile(
                title: Text(
                  option[0].toUpperCase() + option.substring(1),
                ),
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
    setState(() {
      _syncTransitions();
      _transitions = [..._transitions]..[index] = transition;
      _selectedSegment = index;
    });
    unawaited(_previewTransition());
  }

  void _syncTransitions() {
    _transitions = List<String>.generate(
      _segments.length,
      (i) => i < _transitions.length ? _transitions[i] : 'none',
    );
  }

  void _moveSelectedSegment(int delta) {
    final target = _selectedSegment + delta;
    if (target < 0 || target >= _segments.length) return;
    setState(() {
      _syncTransitions();
      final segments = [..._segments];
      final transitions = [..._transitions];
      final segment = segments.removeAt(_selectedSegment);
      final transition = transitions.removeAt(_selectedSegment);
      segments.insert(target, segment);
      transitions.insert(target, transition);
      _segments = segments;
      _transitions = transitions;
      _selectedSegment = target;
      _thumbnails.clear();
    });
    unawaited(_loadThumbnails());
    // Preview the moved clip itself, not clip 1, so the new order is
    // visible immediately.
    unawaited(_seekToSegment(target));
  }

  void _duplicateSelectedSegment() {
    if (_segments.isEmpty) return;
    final duplicateIndex = _selectedSegment + 1;
    setState(() {
      _syncTransitions();
      _segments = [..._segments]
        ..insert(duplicateIndex, _segments[_selectedSegment]);
      _transitions = [..._transitions]
        ..insert(duplicateIndex, _transitions[_selectedSegment]);
      _selectedSegment = duplicateIndex;
      _thumbnails.clear();
    });
    unawaited(_loadThumbnails());
    // Preview the duplicate so it is obvious the copy exists and
    // plays; the timeline now shows it as its own sequential clip.
    unawaited(_seekToSegment(duplicateIndex));
  }

  Future<void> _loadThumbnails() async {
    for (var i = 0; i < _segments.length && i < 16; i++) {
      if (_thumbnails.containsKey(i)) continue;
      try {
        final data = await VideoThumbnail.thumbnailData(
          video: widget.videoFile.path,
          imageFormat: ImageFormat.JPEG,
          timeMs: (_segments[i].start * 1000).round(),
          maxWidth: 160,
          quality: 60,
        );
        if (data != null && mounted) {
          setState(() => _thumbnails[i] = data);
        }
      } catch (_) {
        // Thumbnails are decoration; the gradient clip still works.
      }
    }
  }

  void _splitAtPlayhead() {
    final position = _player.value.position.inMilliseconds / 1000;
    for (var i = 0; i < _segments.length; i++) {
      final segment = _segments[i];
      if (position > segment.start + 0.3 && position < segment.end - 0.3) {
        setState(() {
          _segments = [
            ..._segments.sublist(0, i),
            RangeValues(segment.start, position),
            RangeValues(position, segment.end),
            ..._segments.sublist(i + 1),
          ];
          _transitions = [..._transitions]..insert(i + 1, 'none');
          _syncTransitions();
          _selectedSegment = i + 1;
          _thumbnails.clear();
        });
        unawaited(_loadThumbnails());
        return;
      }
    }
    _show('Move the playhead inside a clip, then tap Split.');
  }

  void _deleteSelectedSegment() {
    if (_segments.length <= 1) {
      _show('Keep at least one clip segment.');
      return;
    }
    setState(() {
      _segments = [..._segments]..removeAt(_selectedSegment);
      if (_selectedSegment < _transitions.length) {
        _transitions = [..._transitions]..removeAt(_selectedSegment);
      }
      _syncTransitions();
      _selectedSegment = _selectedSegment.clamp(0, _segments.length - 1);
      _currentSegment = 0;
      _thumbnails.clear();
    });
    unawaited(_loadThumbnails());
    unawaited(_seekToStart());
  }

  Future<void> _repeatTrim() async {
    _seeking = true;
    try {
      await _seekToStart();
      if (mounted && !_busy) await _play();
    } finally {
      _seeking = false;
    }
  }

  Future<void> _setOverlay(File file, bool video) async {
    VideoPlayerController? controller;
    try {
      if (video) {
        controller = VideoPlayerController.file(
          file,
          videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
        );
        await controller.initialize();
        await controller.setVolume(0);
        await controller.setLooping(true);
      }
      if (!mounted) {
        await controller?.dispose();
        return;
      }
      final oldController = _overlayPlayer;
      setState(() {
        _overlayFile = file;
        _overlayType = video ? 'video' : 'image';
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
    final file = await showModalBottomSheet<File>(
      context: context,
      isScrollControlled: true,
      builder: (_) =>
          const PixabayImagePickerSheet(title: 'LinkUp Image overlay'),
    );
    if (file != null && mounted) await _setOverlay(file, false);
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
        setState(() {
          _backgroundFile = file;
          _backgroundMode = 'fit';
        });
      }
    } catch (error) {
      if (mounted) _show('Could not set the background: $error');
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
      // Looping is handled inside the trim range by _checkTrim.
      await controller.setLooping(false);
      await controller.setVolume(_musicVolume);
      if (!keepTrimAndDelay) {
        _musicTrimStart = 0;
        _musicTrimEnd = null;
        _musicDelay = 0;
      } else {
        final duration = controller.value.duration.inMilliseconds / 1000;
        _musicTrimStart = _musicTrimStart.clamp(0, duration).toDouble();
        if (_musicTrimEnd != null) {
          _musicTrimEnd = _musicTrimEnd!.clamp(_musicTrimStart, duration);
        }
      }
      if (!mounted) {
        await controller.dispose();
        if (owned) await _delete(file);
        return;
      }
      final previous = _musicPlayer;
      final oldFile = _ownsMusic ? _musicFile : null;
      setState(() {
        _musicPlayer = controller;
        _musicFile = file;
        _musicTitle = title;
        _musicCredit = credit;
        _ownsMusic = owned;
      });
      await previous?.dispose();
      if (oldFile != null && oldFile.path != file.path) await _delete(oldFile);
      await _syncMusicToVideo();
      if (_player.value.isPlaying && _musicDelay == 0) {
        await controller.play();
      }
    } catch (_) {
      await controller.dispose();
      if (owned) await _delete(file);
      rethrow;
    }
  }

  Future<void> _pickMusic({required String source}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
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
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _removeMusic() async {
    final controller = _musicPlayer;
    final file = _ownsMusic ? _musicFile : null;
    setState(() {
      _musicPlayer = null;
      _musicFile = null;
      _musicTitle = null;
      _musicCredit = null;
      _ownsMusic = false;
      _musicTrimStart = 0;
      _musicTrimEnd = null;
      _musicDelay = 0;
      _musicPreviewPlaying = false;
    });
    await controller?.dispose();
    if (file != null) await _delete(file);
  }

  Map<String, dynamic> _draftSettings() => {
    'start': _trim.start,
    'end': _trim.end,
    'segments': _segments.map((s) => [s.start, s.end]).toList(),
    'transitions': _transitions,
    'crop': _crop,
    'speed': _speed,
    'originalVolume': _originalVolume,
    'muted': _muted,
    'musicVolume': _musicVolume,
    'musicTitle': _musicTitle,
    'musicCredit': _musicCredit,
    'musicTrimStart': _musicTrimStart,
    'musicTrimEnd': _musicTrimEnd,
    'musicDelay': _musicDelay,
    'filter': _filter,
    'caption': _caption,
    'font': _font,
    'captionColor': _captionColor.toARGB32(),
    'captionX': _captionPosition.dx,
    'captionY': _captionPosition.dy,
    'emoji': _emoji,
    'emojiX': _emojiPosition.dx,
    'emojiY': _emojiPosition.dy,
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
    setState(() => _busy = true);
    try {
      await VideoEditorDraft.save(
        video: widget.videoFile,
        settings: _draftSettings(),
        music: _musicFile,
        overlay: _overlayFile,
        background: _backgroundFile,
      );
      if (mounted) _close();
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
    await _export();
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
    if (_caption.trim().isEmpty && _emoji.isEmpty) return null;
    const width = 540.0;
    final height = (width / _aspect).round();
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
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
    paint(
      _emoji,
      const TextStyle(fontSize: width * .16, color: Colors.white),
      _emojiPosition,
    );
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

  Future<File?> _renderBackground() async {
    if (_backgroundMode != 'fit') return null;
    const width = 720.0;
    final height = (width / _aspect).round();
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    if (_backgroundFile != null) {
      // Re-encode the picked image as a canvas-sized PNG. Gallery and
      // Pixabay files can be WebP/HEIC or extensionless, which the
      // native Media3 image input rejects with a PlatformException
      // ("Could not render the video edits") even though the preview
      // shows them fine. A decoded, cover-cropped PNG always renders.
      final bytes = await _backgroundFile!.readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final image = frame.image;
      final scale = math.max(width / image.width, height / image.height);
      final drawWidth = image.width * scale;
      final drawHeight = image.height * scale;
      canvas.drawImageRect(
        image,
        Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
        Rect.fromLTWH(
          (width - drawWidth) / 2,
          (height - drawHeight) / 2,
          drawWidth,
          drawHeight,
        ),
        Paint()..filterQuality = FilterQuality.high,
      );
      image.dispose();
      codec.dispose();
    } else {
      canvas.drawRect(
        Rect.fromLTWH(0, 0, width, height.toDouble()),
        Paint()..color = _backgroundColor,
      );
    }
    final picture = recorder.endRecording();
    final image = await picture.toImage(width.toInt(), height);
    picture.dispose();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (bytes == null) return null;
    final directory = await getTemporaryDirectory();
    return File(
      '${directory.path}/background_${DateTime.now().microsecondsSinceEpoch}.png',
    ).writeAsBytes(
      bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
    );
  }

  Future<void> _export() async {
    if (_busy || !_ready) return;
    final segments = _segments.isEmpty ? [_trim] : _segments;
    final start = (segments.first.start * 1000).round();
    final end = (segments.last.end * 1000).round();
    final totalMs = segments.fold<int>(
      0,
      (sum, s) => sum + ((s.end - s.start) * 1000).round(),
    );
    if (totalMs < math.min(500, (_duration * 1000).round())) {
      _show('Choose a trim range at least half a second long.');
      return;
    }
    setState(() => _busy = true);
    File? stickers;
    File? background;
    try {
      await _pause();
      stickers = await _renderStickers();
      background = await _renderBackground();
      final output = await VideoEditService().exportEdits(
        videoFile: widget.videoFile,
        trimStartMs: start,
        trimEndMs: end,
        sourceAspectRatio: _player.value.aspectRatio,
        maxExportHeight: math.min(
          _aspect >= 1 ? 720 : 1280,
          ((_aspect >= 1 ? 1280 : 720) / _aspect).floor(),
        ),
        cropAspectRatio: _crop,
        overlayFile: _overlayFile,
        overlayType: _overlayType,
        overlayX: _overlayPosition.dx,
        overlayY: _overlayPosition.dy,
        overlayScale: _overlayScale,
        speed: _speed,
        originalVolume: _audibleVolume,
        musicVolume: _musicVolume,
        musicFile: _musicFile,
        musicTrimStartMs: (_musicTrimStart * 1000).round(),
        musicTrimEndMs: _musicTrimEnd == null
            ? null
            : (_musicTrimEndValue * 1000).round(),
        musicDelayMs: (_musicDelay * 1000).round(), 
        stickerFile: stickers,
        backgroundFile: background,
        colorMatrix: _filters[_filter],
        segments: [
          for (var i = 0; i < segments.length; i++)
            (
              startMs: (segments[i].start * 1000).round(),
              endMs: (segments[i].end * 1000).round(),
              transition: i < _transitions.length ? _transitions[i] : 'none',
            ),
        ],
      );
      if (mounted) {
        final musicCredit = _musicVolume > 0 ? _musicCredit : null;
        final creditMarker = musicCredit?.indexOf(' (Jamendo,') ?? -1;
        _close(
          VideoEditorResult(
            output,
            audioTrackName: _musicVolume > 0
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
      if (mounted) {
        setState(() => _busy = false);
        _show('Could not export edits: $error');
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
        final width = math.min(constraints.maxWidth, 380 * _aspect);
        final size = Size(width, width / _aspect);
        final matrix = _filters[_filter];
        final base = FittedBox(
          fit: _backgroundMode == 'fit' ? BoxFit.contain : BoxFit.cover,
          clipBehavior: Clip.hardEdge,
          child: SizedBox.fromSize(
            size: _player.value.size,
            child: VideoPlayer(_player),
          ),
        );
        final overlayWidth = width * _overlayScale;
        final overlayHeight = math.min(
          size.height,
          overlayWidth / (_overlayPlayer?.value.aspectRatio ?? 1.4),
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
                        ? Image.file(_backgroundFile!, fit: BoxFit.cover)
                        : ColoredBox(color: _backgroundColor),
                  ValueListenableBuilder<double>(
                    valueListenable: _transitionProgress,
                    builder: (context, progress, child) {
                      final type =
                          _currentSegment < _transitions.length
                          ? _transitions[_currentSegment]
                          : 'none';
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
                  if (_emoji.isNotEmpty)
                    _dragLayer(
                      _emojiPosition,
                      size,
                      width * .24,
                      width * .21,
                      Center(
                        child: Text(
                          _emoji,
                          textScaler: TextScaler.noScaling,
                          style: TextStyle(fontSize: width * .16),
                        ),
                      ),
                      (position) => setState(() => _emojiPosition = position),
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
                        onPressed: _busy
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

  Widget _timeline(bool editable) {
    if (!_ready || _duration <= 0) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        // Sequential timeline: clips sit back-to-back in export order,
        // each as wide as its duration. Positioning by source time
        // made duplicates overlap invisibly and move left/right look
        // like nothing happened.
        final durations = [
          for (final segment in _segments)
            math.max(0.1, segment.end - segment.start),
        ];
        final totalDuration = durations.fold<double>(0, (a, b) => a + b);
        final offsets = <double>[];
        var running = 0.0;
        for (final duration in durations) {
          offsets.add(running);
          running += duration;
        }
        double xForClip(int index) =>
            totalDuration <= 0 ? 0 : offsets[index] / totalDuration * width;
        double widthForClip(int index) => totalDuration <= 0
            ? width
            : durations[index] / totalDuration * width;
        void seekAt(double dx) {
          if (totalDuration <= 0) return;
          final timelineSeconds =
              (dx / width * totalDuration).clamp(0.0, totalDuration);
          for (var i = 0; i < _segments.length; i++) {
            if (timelineSeconds <= offsets[i] + durations[i] ||
                i == _segments.length - 1) {
              final within = (timelineSeconds - offsets[i]).clamp(
                0.0,
                durations[i],
              );
              _currentSegment = i;
              _selectedSegment = i;
              unawaited(
                _player.seekTo(
                  Duration(
                    milliseconds: ((_segments[i].start + within) * 1000)
                        .round(),
                  ),
                ),
              );
              return;
            }
          }
        }

        return GestureDetector(
          onTapDown: editable ? (d) => seekAt(d.localPosition.dx) : null,
          onHorizontalDragUpdate: editable
              ? (d) => seekAt(d.localPosition.dx)
              : null,
          child: SizedBox(
            height: 56,
            child: Stack(
              children: [
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
                for (var i = 0; i < _segments.length; i++)
                  Positioned(
                    left: xForClip(i),
                    width: math.max(4, widthForClip(i) - 2),
                    top: 6,
                    bottom: 6,
                    child: GestureDetector(
                      onTap: () {
                        setState(() => _selectedSegment = i);
                        unawaited(_seekToSegment(i));
                      },
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: const LinearGradient(
                              colors: [Color(0xFF3B82F6), Color(0xFF8B5CF6)],
                            ),
                            border: Border.all(
                              color: i == _selectedSegment
                                  ? Colors.white
                                  : Colors.transparent,
                              width: 2,
                            ),
                          ),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              if (_thumbnails[i] != null)
                                Image.memory(
                                  _thumbnails[i]!,
                                  fit: BoxFit.cover,
                                ),
                              ColoredBox(
                                color: Colors.black.withValues(alpha: 0.25),
                              ),
                              Center(
                                child: Text(
                                  '${i + 1}',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              if (i > 0 &&
                                  i < _transitions.length &&
                                  _transitions[i] != 'none')
                                const Positioned(
                                  left: 2,
                                  top: 2,
                                  child: Icon(
                                    Icons.auto_awesome,
                                    color: Colors.amber,
                                    size: 12,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                // CapCut-style transition diamonds between clips:
                // tap one to pick Fade, Zoom or Slide for that cut.
                for (var i = 1; i < _segments.length; i++)
                  Positioned(
                    left: xForClip(i) - 11,
                    top: 17,
                    child: GestureDetector(
                      onTap: editable
                          ? () => _showTransitionPicker(i)
                          : null,
                      child: Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          color:
                              i < _transitions.length &&
                                  _transitions[i] != 'none'
                              ? const Color(0xFF00E5FF)
                              : Colors.white,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.black26),
                        ),
                        child: const Icon(
                          Icons.swap_horiz_rounded,
                          size: 14,
                          color: Colors.black87,
                        ),
                      ),
                    ),
                  ),
                ValueListenableBuilder(
                  valueListenable: _player,
                  builder: (context, value, _) {
                    final index = _currentSegment.clamp(
                      0,
                      _segments.length - 1,
                    );
                    final within =
                        (value.position.inMilliseconds / 1000 -
                                _segments[index].start)
                            .clamp(0.0, durations[index]);
                    final left = totalDuration <= 0
                        ? 0.0
                        : (offsets[index] + within) / totalDuration * width;
                    return Positioned(
                      left: left - 1,
                      top: 0,
                      bottom: 0,
                      child: Container(width: 2, color: Colors.white),
                    );
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  static const _toolForSection = <String, String>{
    'Choose your music · trim & delay': 'music',
    'Text and stickers': 'text',
    'Filters': 'filter',
    'Speed': 'speed',
    'Aspect ratio': 'ratio',
    'Background': 'background',
    'Image or video overlay': 'overlay',
  };

  Widget _section(String title, List<Widget> children) {
    // Timeline is always visible; other sections are tool panels
    // that open one at a time from the tool bar.
    if (title != 'Timeline' && _toolForSection[title] != _tool) {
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
      ('trim', Icons.content_cut_rounded, 'Trim'),
      ('music', Icons.music_note_rounded, 'Music'),
      ('text', Icons.text_fields_rounded, 'Text'),
      ('filter', Icons.auto_fix_high_rounded, 'Filter'),
      ('speed', Icons.speed_rounded, 'Speed'),
      ('ratio', Icons.aspect_ratio_rounded, 'Ratio'),
      ('background', Icons.wallpaper_rounded, 'Background'),
      ('overlay', Icons.layers_rounded, 'Overlay'),
    ];
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final (id, icon, label) in tools)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  avatar: Icon(icon, size: 17),
                  label: Text(label),
                  selected: _tool == id,
                  onSelected: (_) => setState(() => _tool = id),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Play/pause the added music on its own, from the trim start,
  /// so it can be heard right after adding.
  Future<void> _toggleMusicPreview() async {
    final player = _musicPlayer;
    if (player == null) return;
    if (_musicPreviewPlaying) {
      await player.pause();
      if (mounted) setState(() => _musicPreviewPlaying = false);
      return;
    }
    await player.seekTo(
      Duration(milliseconds: (_musicTrimStart * 1000).round()),
    );
    await player.setVolume(_musicVolume);
    await player.play();
    if (mounted) setState(() => _musicPreviewPlaying = true);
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
    final editable = _ready && !_busy;
    final content = <Widget>[
            _preview(),
            _toolBar(),
            _section('Timeline', [
              _timeline(editable),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${_segments.length} clip${_segments.length == 1 ? '' : 's'} · '
                      '${_time(_trim.start)} to ${_time(_trim.end)}',
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: editable ? _splitAtPlayhead : null,
                    icon: const Icon(Icons.content_cut_rounded, size: 16),
                    label: const Text('Split'),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: editable ? _deleteSelectedSegment : null,
                    icon: const Icon(Icons.delete_outline_rounded, size: 16),
                    label: const Text('Delete clip'),
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: editable && _selectedSegment > 0
                        ? () => _moveSelectedSegment(-1)
                        : null,
                    icon: const Icon(Icons.arrow_back_rounded, size: 16),
                    label: const Text('Move left'),
                  ),
                  OutlinedButton.icon(
                    onPressed:
                        editable && _selectedSegment < _segments.length - 1
                        ? () => _moveSelectedSegment(1)
                        : null,
                    icon: const Icon(Icons.arrow_forward_rounded, size: 16),
                    label: const Text('Move right'),
                  ),
                  OutlinedButton.icon(
                    onPressed: editable ? _duplicateSelectedSegment : null,
                    icon: const Icon(Icons.copy_rounded, size: 16),
                    label: const Text('Duplicate'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                _selectedSegment == 0
                    ? 'Transition into clip 1 is not used. Select a later clip.'
                    : 'Transition into clip ${_selectedSegment + 1}',
                style: const TextStyle(fontSize: 12, color: Colors.white70),
              ),
              Wrap(
                spacing: 8,
                children: [
                  for (final transition in ['none', 'fade', 'zoom', 'slide'])
                    ChoiceChip(
                      label: Text(
                        transition[0].toUpperCase() + transition.substring(1),
                      ),
                      selected:
                          _selectedSegment < _transitions.length &&
                          _transitions[_selectedSegment] == transition,
                      onSelected: !editable || _selectedSegment == 0
                          ? null
                          : (_) {
                              setState(() {
                                _syncTransitions();
                                _transitions = [..._transitions]
                                  ..[_selectedSegment] = transition;
                              });
                              // Play through the cut so the chosen
                              // transition is visible right away:
                              // start 1s before the previous clip
                              // ends and let playback cross into
                              // this clip.
                              unawaited(_previewTransition());
                            },
                    ),
                ],
              ),
              RangeSlider(
                values: _trim,
                max: _ready && _duration > 0 ? _duration : 1,
                onChanged: !editable
                    ? null
                    : (values) => setState(() {
                        _trim = values;
                        _segments = [values];
                        _transitions = ['none'];
                        _selectedSegment = 0;
                        _currentSegment = 0;
                        _thumbnails.clear();
                      }),
                onChangeEnd: !editable ? null : (_) => _seekToStart(),
              ),
              const Text(
                'Drag on the timeline to move the playhead. Split cuts the '
                'clip there; delete removes the selected clip. Changing the '
                'trim range resets splits.',
                style: TextStyle(fontSize: 12, color: Colors.white60),
              ),
            ]),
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
                    onPressed: editable
                        ? () => _pickMusic(source: 'jamendo')
                        : null,
                    icon: const Icon(Icons.library_music_outlined),
                    label: const Text('LinkUp Audio'),
                  ),
                  OutlinedButton.icon(
                    onPressed: editable
                        ? () => _pickMusic(source: 'jiosaavn')
                        : null,
                    icon: const Icon(Icons.music_note_rounded),
                    label: const Text('LinkUp Music'),
                  ),
                  OutlinedButton.icon(
                    onPressed: editable
                        ? () => _pickMusic(source: 'device')
                        : null,
                    icon: const Icon(Icons.folder_open),
                    label: const Text('From device'),
                  ),
                ],
              ),
              if (_musicTitle != null) ...[
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: IconButton.filled(
                    tooltip: _musicPreviewPlaying
                        ? 'Pause music'
                        : 'Play music',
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
                    style: const TextStyle(
                      fontSize: 12,
                      color: Colors.white70,
                    ),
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
                onChanged: !editable || _musicTitle == null || _musicDuration <= 0
                    ? null
                    : (values) => setState(() {
                        _musicTrimStart = values.start;
                        _musicTrimEnd = values.end >= _musicDuration - 0.05
                            ? null
                            : values.end;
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
                    style: const TextStyle(
                      fontSize: 12,
                      color: Colors.white70,
                    ),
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
              const Text(
                'Drag Trim audio to choose which part of the song plays. '
                'Music delay starts the song a few seconds into the video.',
                style: TextStyle(fontSize: 12, color: Colors.white60),
              ),
            ]),
            _section('Text and stickers', [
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
                      tooltip:
                          'Text color ${color.toARGB32().toRadixString(16)}',
                      selected: _captionColor == color,
                      onSelected: !editable
                          ? null
                          : (_) => setState(() => _captionColor = color),
                    ),
                ],
              ),
              Wrap(
                spacing: 8,
                children: [
                  for (final emoji in ['✨', '❤️', '🔥', '😂', '👏', '🎬'])
                    ChoiceChip(
                      label: Text(emoji),
                      selected: _emoji == emoji,
                      onSelected: !editable
                          ? null
                          : (selected) =>
                                setState(() => _emoji = selected ? emoji : ''),
                    ),
                ],
              ),
              if (_caption.isNotEmpty || _emoji.isNotEmpty)
                const Text(
                  'Drag the text or sticker on the preview to move it.',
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
                              await _seekToStart();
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
                    onSelected: !editable
                        ? null
                        : (_) => setState(() => _backgroundMode = 'fill'),
                  ),
                  ChoiceChip(
                    label: const Text('Fit with background'),
                    selected: _backgroundMode == 'fit',
                    onSelected: !editable
                        ? null
                        : (_) => setState(() => _backgroundMode = 'fit'),
                  ),
                ],
              ),
              if (_backgroundMode == 'fit') ...[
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
                            _backgroundFile == null &&
                            _backgroundColor == color,
                        onSelected: !editable
                            ? null
                            : (_) => setState(() {
                                _backgroundColor = color;
                                _backgroundFile = null;
                              }),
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
                  'The whole video fits inside the frame over this background.',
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
