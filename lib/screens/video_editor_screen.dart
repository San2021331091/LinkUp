import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:video_player/video_player.dart';
import 'package:vibely/services/video_edit_service.dart';

class VideoEditorScreen extends StatefulWidget {
  const VideoEditorScreen({super.key, required this.videoFile});

  final File videoFile;

  @override
  State<VideoEditorScreen> createState() => _VideoEditorScreenState();
}

class _VideoEditorScreenState extends State<VideoEditorScreen> {
  static const _background = Color(0xFF001527);
  static const _accent = Color(0xFF6D7CFF);
  static const _cropRatios = <(String, double?)>[
    ('Original', null),
    ('9:16', 9 / 16),
    ('1:1', 1),
    ('16:9', 16 / 9),
  ];

  late final VideoPlayerController _player;
  VideoPlayerController? _overlayPreviewPlayer;
  final ImagePicker _picker = ImagePicker();
  final VideoEditService _editor = VideoEditService();
  RangeValues _trim = const RangeValues(0, 1);
  double? _cropRatio;
  File? _overlayFile;
  String? _overlayType;
  double _overlayX = 0.72;
  double _overlayY = 0.72;
  double _overlayScale = 0.26;
  bool _ready = false;
  bool _exporting = false;

  double get _durationSeconds =>
      _ready ? math.max(0.1, _player.value.duration.inMilliseconds / 1000) : 1;

  @override
  void initState() {
    super.initState();
    _player = VideoPlayerController.file(widget.videoFile);
    _initialize();
  }

  Future<void> _initialize() async {
    try {
      await _player.initialize();
      await _player.setLooping(true);
      if (!mounted) return;
      final duration = _player.value.duration.inMilliseconds / 1000;
      setState(() {
        _ready = true;
        _trim = RangeValues(0, math.max(0.1, duration));
      });
      await _player.play();
    } catch (error) {
      if (mounted) _showMessage('Could not preview this video: $error');
    }
  }

  @override
  void dispose() {
    _player.dispose();
    _overlayPreviewPlayer?.dispose();
    super.dispose();
  }

  Future<void> _pickOverlay({required bool video}) async {
    VideoPlayerController? previewPlayer;
    try {
      final picked = video
          ? await _picker.pickVideo(source: ImageSource.gallery)
          : await _picker.pickImage(source: ImageSource.gallery);
      if (picked == null || !mounted) return;

      if (video) {
        previewPlayer = VideoPlayerController.file(File(picked.path));
        try {
          await previewPlayer.initialize();
          await previewPlayer.setVolume(0);
          await previewPlayer.setLooping(true);
          await previewPlayer.play();
        } catch (_) {
          await previewPlayer.dispose();
          previewPlayer = null;
        }
      }

      final oldPreviewPlayer = _overlayPreviewPlayer;
      setState(() {
        _overlayFile = File(picked.path);
        _overlayType = video ? 'video' : 'image';
        _overlayPreviewPlayer = previewPlayer;
        _overlayX = 0.72;
        _overlayY = 0.72;
      });
      if (oldPreviewPlayer != null) await oldPreviewPlayer.dispose();
    } catch (error) {
      await previewPlayer?.dispose();
      if (mounted) _showMessage('Could not open the selected overlay: $error');
    }
  }

  Future<void> _applyEdits() async {
    if (!_ready || _exporting) return;
    final durationMs = _player.value.duration.inMilliseconds;
    final startMs = (_trim.start * 1000).round().clamp(0, durationMs);
    final endMs = (_trim.end * 1000).round().clamp(0, durationMs);
    if (endMs - startMs < 500) {
      _showMessage('Choose a clip that is at least half a second long.');
      return;
    }

    final hasTrim = startMs > 0 || endMs < durationMs - 100;
    if (!hasTrim && _cropRatio == null && _overlayFile == null) {
      if (mounted) Navigator.of(context).pop(widget.videoFile);
      return;
    }

    setState(() => _exporting = true);
    await _player.pause();
    await _overlayPreviewPlayer?.pause();
    try {
      final edited = await _editor.exportEdits(
        videoFile: widget.videoFile,
        trimStartMs: startMs,
        trimEndMs: endMs,
        sourceAspectRatio: _player.value.aspectRatio,
        cropAspectRatio: _cropRatio,
        overlayFile: _overlayFile,
        overlayType: _overlayType,
        overlayX: _overlayX,
        overlayY: _overlayY,
        overlayScale: _overlayScale,
      );
      if (mounted) Navigator.of(context).pop(edited);
    } catch (error) {
      if (mounted) {
        await _player.play();
        await _overlayPreviewPlayer?.play();
        setState(() => _exporting = false);
        _showMessage('Could not export edits: $error');
      }
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
  }

  String _timeLabel(double seconds) {
    final value = seconds.round();
    final minutes = value ~/ 60;
    final remainder = value % 60;
    return '$minutes:${remainder.toString().padLeft(2, '0')}';
  }

  Widget _buildPreview() {
    final ratio =
        _cropRatio ??
        (_ready && _player.value.aspectRatio > 0
            ? _player.value.aspectRatio
            : 9 / 16);
    return LayoutBuilder(
      builder: (context, constraints) {
        var width = constraints.maxWidth;
        var height = width / ratio;
        if (height > 360) {
          height = 360;
          width = height * ratio;
        }
        return Center(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(22),
            child: SizedBox(
              width: width,
              height: height,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (_ready)
                    FittedBox(
                      fit: BoxFit.cover,
                      clipBehavior: Clip.hardEdge,
                      child: SizedBox(
                        width: _player.value.size.width,
                        height: _player.value.size.height,
                        child: VideoPlayer(_player),
                      ),
                    )
                  else
                    const Center(
                      child: CircularProgressIndicator(color: Colors.white),
                    ),
                  if (_overlayFile != null)
                    Positioned.fill(
                      child: LayoutBuilder(
                        builder: (context, bounds) {
                          final overlayWidth = bounds.maxWidth * _overlayScale;
                          final videoAspect =
                              _overlayPreviewPlayer?.value.aspectRatio ?? 0;
                          final overlayAspect = videoAspect > 0
                              ? videoAspect
                              : 1 / 0.72;
                          final overlayHeight = overlayWidth / overlayAspect;
                          final left =
                              (_overlayX * bounds.maxWidth - overlayWidth / 2)
                                  .clamp(0.0, bounds.maxWidth - overlayWidth);
                          final top =
                              (_overlayY * bounds.maxHeight - overlayHeight / 2)
                                  .clamp(0.0, bounds.maxHeight - overlayHeight);
                          return Stack(
                            children: [
                              Positioned(
                                left: left,
                                top: top,
                                width: overlayWidth,
                                height: overlayHeight,
                                child: GestureDetector(
                                  onPanUpdate: (details) {
                                    setState(() {
                                      _overlayX =
                                          (_overlayX +
                                                  details.delta.dx /
                                                      bounds.maxWidth)
                                              .clamp(0.05, 0.95);
                                      _overlayY =
                                          (_overlayY +
                                                  details.delta.dy /
                                                      bounds.maxHeight)
                                              .clamp(0.05, 0.95);
                                    });
                                  },
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: Colors.black.withValues(
                                        alpha: 0.55,
                                      ),
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                        color: Colors.white,
                                        width: 2,
                                      ),
                                    ),
                                    child: _overlayType == 'image'
                                        ? ClipRRect(
                                            borderRadius: BorderRadius.circular(
                                              10,
                                            ),
                                            child: Image.file(
                                              _overlayFile!,
                                              fit: BoxFit.contain,
                                            ),
                                          )
                                        : _overlayPreviewPlayer != null &&
                                              _overlayPreviewPlayer!
                                                  .value
                                                  .isInitialized
                                        ? ClipRRect(
                                            borderRadius: BorderRadius.circular(
                                              10,
                                            ),
                                            child: VideoPlayer(
                                              _overlayPreviewPlayer!,
                                            ),
                                          )
                                        : const Center(
                                            child: Icon(
                                              Icons.play_circle_fill_rounded,
                                              color: Colors.white,
                                              size: 38,
                                            ),
                                          ),
                                  ),
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                  Positioned(
                    right: 10,
                    top: 10,
                    child: IconButton.filledTonal(
                      onPressed: () => setState(() {
                        _player.value.isPlaying
                            ? _player.pause()
                            : _player.play();
                      }),
                      icon: Icon(
                        _player.value.isPlaying
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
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

  Widget _sectionLabel(String title, {String? hint}) => Row(
    children: [
      Expanded(
        child: Text(
          title,
          style: GoogleFonts.poppins(
            color: Colors.white,
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      if (hint != null)
        Text(
          hint,
          style: GoogleFonts.poppins(
            color: const Color(0xFF9EABC1),
            fontSize: 11,
          ),
        ),
    ],
  );

  Widget _buildTrimControls() {
    final max = _durationSeconds;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionLabel(
          'Trim clip',
          hint: '${_timeLabel(_trim.start)} – ${_timeLabel(_trim.end)}',
        ),
        RangeSlider(
          values: RangeValues(
            _trim.start.clamp(0, max),
            _trim.end.clamp(0, max),
          ),
          min: 0,
          max: max,
          divisions: math.max(1, (max * 2).round()),
          activeColor: _accent,
          inactiveColor: Colors.white.withValues(alpha: 0.16),
          onChanged: !_ready || _exporting
              ? null
              : (values) {
                  setState(() => _trim = values);
                  _player.seekTo(
                    Duration(milliseconds: (values.start * 1000).round()),
                  );
                },
        ),
        Text(
          'Drag both handles to choose the part to upload.',
          style: GoogleFonts.poppins(
            color: const Color(0xFF9EABC1),
            fontSize: 11,
          ),
        ),
      ],
    );
  }

  Widget _buildCropControls() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _sectionLabel('Crop video'),
      const SizedBox(height: 10),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: _cropRatios.map((option) {
          final selected = _cropRatio == option.$2;
          return ChoiceChip(
            label: Text(option.$1),
            selected: selected,
            onSelected: _exporting
                ? null
                : (_) => setState(() => _cropRatio = option.$2),
            selectedColor: _accent,
            backgroundColor: const Color(0xFF12263B),
            labelStyle: GoogleFonts.poppins(
              color: Colors.white,
              fontSize: 12,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            ),
            side: BorderSide.none,
          );
        }).toList(),
      ),
    ],
  );

  Widget _buildOverlayControls() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _sectionLabel('Add overlay', hint: 'Drag it on the preview to position'),
      const SizedBox(height: 10),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          OutlinedButton.icon(
            onPressed: _exporting ? null : () => _pickOverlay(video: false),
            icon: const Icon(Icons.image_outlined),
            label: const Text('Add image'),
          ),
          OutlinedButton.icon(
            onPressed: _exporting ? null : () => _pickOverlay(video: true),
            icon: const Icon(Icons.video_library_outlined),
            label: const Text('Add video'),
          ),
          if (_overlayFile != null)
            IconButton(
              tooltip: 'Remove overlay',
              onPressed: () => setState(() {
                _overlayFile = null;
                _overlayType = null;
                _overlayPreviewPlayer?.dispose();
                _overlayPreviewPlayer = null;
              }),
              icon: const Icon(Icons.delete_outline_rounded),
            ),
        ],
      ),
      if (_overlayFile != null) ...[
        const SizedBox(height: 4),
        Row(
          children: [
            const Icon(
              Icons.open_with_rounded,
              color: Color(0xFFB9C5FF),
              size: 18,
            ),
            Expanded(
              child: Slider(
                value: _overlayScale,
                min: 0.12,
                max: 0.5,
                activeColor: _accent,
                onChanged: (value) => setState(() => _overlayScale = value),
              ),
            ),
          ],
        ),
      ],
    ],
  );

  Widget _buildExportButton() => SafeArea(
    top: false,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
      child: SizedBox(
        width: double.infinity,
        height: 54,
        child: FilledButton.icon(
          onPressed: !_ready || _exporting ? null : _applyEdits,
          style: FilledButton.styleFrom(
            backgroundColor: _accent,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
          ),
          icon: _exporting
              ? const SizedBox(
                  width: 19,
                  height: 19,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.check_rounded),
          label: Text(
            _exporting ? 'Rendering edited video…' : 'Use edited video',
            style: GoogleFonts.poppins(fontWeight: FontWeight.w600),
          ),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _background,
      appBar: AppBar(
        backgroundColor: _background,
        foregroundColor: Colors.white,
        title: Text(
          'Edit video',
          style: GoogleFonts.poppins(fontSize: 18, fontWeight: FontWeight.w600),
        ),
      ),
      body: Column(
        children: [
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildPreview(),
                  const SizedBox(height: 18),
                  _buildTrimControls(),
                  const SizedBox(height: 16),
                  _buildCropControls(),
                  const SizedBox(height: 16),
                  _buildOverlayControls(),
                ],
              ),
            ),
          ),
          _buildExportButton(),
        ],
      ),
    );
  }
}
