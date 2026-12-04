import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';
import 'package:vibely/models/jamendo_track.dart';
import 'package:vibely/services/jamendo_music_service.dart';
import 'package:vibely/services/video_audio_editor.dart';
import 'package:vibely/services/video_edit_service.dart';
import 'package:vibely/services/video_editor_draft.dart';
import 'package:vibely/widgets/jamendo_track_picker_sheet.dart';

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
  const VideoEditorScreen({super.key, required this.videoFile, this.draft});

  final File videoFile;
  final VideoEditorDraft? draft;

  @override
  State<VideoEditorScreen> createState() => _VideoEditorScreenState();
}

class _VideoEditorScreenState extends State<VideoEditorScreen> {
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
  String? _previewError;
  RangeValues _trim = const RangeValues(0, 1);
  double? _crop = 9 / 16;
  double _speed = 1;
  double _originalVolume = 1;
  double _musicVolume = .65;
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

  double get _duration => _player.value.duration.inMilliseconds / 1000;
  double get _aspect => (_crop ?? _player.value.aspectRatio).clamp(.2, 5);
  double get _audibleVolume => _muted ? 0 : _originalVolume;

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
        );
      }
      if (!mounted) return;
      setState(() => _ready = true);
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
    _overlayFile = draft.asset('overlay');
    _overlayType = settings['overlayType'] as String?;
    _musicFile = draft.asset('music');
    _musicTitle = settings['musicTitle'] as String?;
    _musicCredit = settings['musicCredit'] as String?;
  }

  @override
  void dispose() {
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
    if (_player.value.position.inMilliseconds >= (_trim.end * 1000).round()) {
      await _seekToStart();
    }
    await _player.play();
    await _overlayPlayer?.play();
    await _musicPlayer?.play();
  }

  Future<void> _pause() async {
    await _player.pause();
    await _overlayPlayer?.pause();
    await _musicPlayer?.pause();
  }

  Future<void> _seekToStart() async {
    await _player.seekTo(Duration(milliseconds: (_trim.start * 1000).round()));
    await _overlayPlayer?.seekTo(Duration.zero);
    await _musicPlayer?.seekTo(Duration.zero);
  }

  void _checkTrim() {
    final value = _player.value;
    if (!_ready || _busy || _seeking || _trim.end <= _trim.start) return;
    if ((value.isPlaying || value.isCompleted) &&
        value.position.inMilliseconds >= (_trim.end * 1000).round()) {
      unawaited(_repeatTrim());
    }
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

  Future<void> _setMusic(
    File file,
    String title, {
    String? credit,
    required bool owned,
  }) async {
    final controller = VideoPlayerController.file(
      file,
      videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
    );
    try {
      await controller.initialize();
      await controller.setLooping(true);
      await controller.setVolume(_musicVolume);
      final duration = controller.value.duration.inMilliseconds;
      if (duration > 0) {
        final elapsed =
            (_player.value.position.inMilliseconds - _trim.start * 1000) /
            _speed;
        await controller.seekTo(
          Duration(milliseconds: math.max(0, elapsed.round()) % duration),
        );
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
      if (_player.value.isPlaying) await controller.play();
    } catch (_) {
      await controller.dispose();
      if (owned) await _delete(file);
      rethrow;
    }
  }

  Future<void> _pickMusic({required bool jamendo}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (jamendo) {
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
          credit:
              '${track.title} by ${track.artist} (Jamendo, ${track.license}) • ${track.attributionUrl}',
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
    });
    await controller?.dispose();
    if (file != null) await _delete(file);
  }

  Map<String, dynamic> _draftSettings() => {
    'start': _trim.start,
    'end': _trim.end,
    'crop': _crop,
    'speed': _speed,
    'originalVolume': _originalVolume,
    'muted': _muted,
    'musicVolume': _musicVolume,
    'musicTitle': _musicTitle,
    'musicCredit': _musicCredit,
    'filter': _filter,
    'caption': _caption,
    'font': _font,
    'captionColor': _captionColor.toARGB32(),
    'captionX': _captionPosition.dx,
    'captionY': _captionPosition.dy,
    'emoji': _emoji,
    'emojiX': _emojiPosition.dx,
    'emojiY': _emojiPosition.dy,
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
    setState(() => _allowPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop(result);
    });
  }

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

  Future<void> _export() async {
    if (_busy || !_ready) return;
    final start = (_trim.start * 1000).round();
    final end = (_trim.end * 1000).round();
    if (end - start < math.min(500, (_duration * 1000).round())) {
      _show('Choose a trim range at least half a second long.');
      return;
    }
    setState(() => _busy = true);
    File? stickers;
    try {
      await _pause();
      stickers = await _renderStickers();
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
        stickerFile: stickers,
        colorMatrix: _filters[_filter],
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
          fit: BoxFit.cover,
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
                  if (matrix == null)
                    base
                  else
                    ColorFiltered(
                      colorFilter: ColorFilter.matrix(matrix),
                      child: base,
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

  Widget _section(String title, List<Widget> children) => Padding(
    padding: const EdgeInsets.only(top: 18),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 6),
        ...children,
      ],
    ),
  );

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
          children: [
            _preview(),
            _section('Trim clip', [
              Text('${_time(_trim.start)} to ${_time(_trim.end)}'),
              RangeSlider(
                values: _trim,
                max: _ready && _duration > 0 ? _duration : 1,
                onChanged: !editable
                    ? null
                    : (values) => setState(() => _trim = values),
                onChangeEnd: !editable ? null : (_) => _seekToStart(),
              ),
            ]),
            _section('Sound', [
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
                    onPressed: editable ? () => _pickMusic(jamendo: true) : null,
                    icon: const Icon(Icons.library_music_outlined),
                    label: const Text('Jamendo'),
                  ),
                  OutlinedButton.icon(
                    onPressed: editable
                        ? () => _pickMusic(jamendo: false)
                        : null,
                    icon: const Icon(Icons.folder_open),
                    label: const Text('From device'),
                  ),
                ],
              ),
              if (_musicTitle != null) ...[
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(_musicTitle!),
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
          ],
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
