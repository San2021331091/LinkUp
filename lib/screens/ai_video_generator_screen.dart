import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:vibely/services/linkup_ai_service.dart';
import 'package:video_player/video_player.dart';

class AiVideoGeneratorScreen extends StatefulWidget {
  const AiVideoGeneratorScreen({super.key, required this.service});

  final LinkUpAIService service;

  @override
  State<AiVideoGeneratorScreen> createState() => _AiVideoGeneratorScreenState();
}

class _AiVideoGeneratorScreenState extends State<AiVideoGeneratorScreen> {
  final TextEditingController _prompt = TextEditingController();
  bool _generating = false;
  bool _handedOff = false;
  String _status = '';
  String? _error;
  String? _projectId;
  File? _videoFile;
  VideoPlayerController? _videoController;

  @override
  void dispose() {
    _prompt.dispose();
    final player = _videoController;
    final file = _videoFile;
    if (file != null && !_handedOff) {
      unawaited(_disposeAndDelete(player, file));
    } else if (player != null) {
      unawaited(player.dispose());
    }
    super.dispose();
  }

  Future<void> _disposeAndDelete(
    VideoPlayerController? player,
    File file,
  ) async {
    await player?.dispose();
    if (await file.exists()) await file.delete();
  }

  Future<void> _generate() async {
    final prompt = _prompt.text.trim();
    if (_generating || prompt.length < 5) return;
    File? downloadedFile;
    setState(() {
      _generating = true;
      _status = 'Starting video generation…';
      _error = null;
      _projectId = null;
    });

    try {
      var project = await widget.service.generateVideo(prompt);
      _projectId = project.id;
      for (var attempt = 0; attempt < 120; attempt += 1) {
        if (!mounted) return;
        if (project.status == 'complete') break;
        if (project.status == 'error' || project.status == 'canceled') {
          throw LinkUpAIException(
            project.error?.trim().isNotEmpty == true
                ? project.error!
                : 'Linkup AI could not finish this video.',
          );
        }
        setState(() {
          _status = project.status == 'queued'
              ? 'Waiting for Linkup AI…'
              : 'Creating your video…';
        });
        await Future<void>.delayed(const Duration(seconds: 5));
        if (!mounted) return;
        project = await widget.service.getVideoStatus(project.id);
      }

      if (project.status != 'complete') {
        throw const LinkUpAIException(
          'Video generation is taking longer than expected. Please try again later.',
        );
      }
      final videoUrl = project.videoUrl;
      if (videoUrl == null || videoUrl.isEmpty) {
        throw const LinkUpAIException(
          'Linkup AI finished without a video file.',
        );
      }
      if (mounted) setState(() => _status = 'Downloading your video…');
      final file = await widget.service.downloadGeneratedVideo(videoUrl);
      downloadedFile = file;
      final player = VideoPlayerController.file(file);
      await player.initialize();
      await player.setLooping(true);
      if (!mounted) {
        await player.dispose();
        if (await file.exists()) await file.delete();
        return;
      }
      setState(() {
        _videoFile = file;
        _videoController = player;
        _status = 'Video ready';
      });
      await player.play();
    } catch (error) {
      final file = downloadedFile;
      if (file != null &&
          _videoFile?.path != file.path &&
          await file.exists()) {
        await file.delete();
      }
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _generating = false);
    }
  }

  void _useVideo() {
    final file = _videoFile;
    if (file == null) return;
    _handedOff = true;
    Navigator.of(context).pop<File>(file);
  }

  @override
  Widget build(BuildContext context) {
    final player = _videoController;
    return Scaffold(
      backgroundColor: const Color(0xFF10121B),
      appBar: AppBar(
        backgroundColor: const Color(0xFF10121B),
        foregroundColor: Colors.white,
        title: Text(
          'Generate a video',
          style: GoogleFonts.poppins(fontWeight: FontWeight.w600),
        ),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Describe the video you want',
                style: GoogleFonts.poppins(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Linkup AI will create a 5-second vertical clip. Generation uses your Linkup AI credits.',
                style: GoogleFonts.poppins(
                  color: Colors.white60,
                  fontSize: 12,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _prompt,
                enabled: !_generating,
                onChanged: (_) => setState(() {}),
                maxLength: 2000,
                minLines: 3,
                maxLines: 6,
                textCapitalization: TextCapitalization.sentences,
                style: const TextStyle(color: Colors.white),
                decoration: InputDecoration(
                  hintText: 'A slow-motion city street at sunset…',
                  hintStyle: const TextStyle(color: Colors.white38),
                  counterStyle: const TextStyle(color: Colors.white38),
                  filled: true,
                  fillColor: const Color(0xFF242633),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              FilledButton.icon(
                onPressed: _generating || _prompt.text.trim().length < 5
                    ? null
                    : _generate,
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF7C5CFC),
                  foregroundColor: Colors.white,
                  minimumSize: const Size.fromHeight(50),
                ),
                icon: _generating
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.movie_creation_outlined),
                label: Text(_generating ? _status : 'Create video'),
              ),
              if (_generating) ...[
                const SizedBox(height: 12),
                const LinearProgressIndicator(color: Color(0xFF9B86FF)),
                if (_projectId != null) ...[
                  const SizedBox(height: 7),
                  Text(
                    'Project ${_projectId!}',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white38, fontSize: 11),
                  ),
                ],
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  style: const TextStyle(color: Colors.orangeAccent),
                ),
              ],
              if (player != null && player.value.isInitialized) ...[
                const SizedBox(height: 18),
                Center(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(18),
                    child: SizedBox(
                      height: 390,
                      child: AspectRatio(
                        aspectRatio: player.value.aspectRatio,
                        child: VideoPlayer(player),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                FilledButton.icon(
                  onPressed: _useVideo,
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF2563EB),
                    foregroundColor: Colors.white,
                    minimumSize: const Size.fromHeight(50),
                  ),
                  icon: const Icon(Icons.upload_rounded),
                  label: const Text('Use this video in LinkUp'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
