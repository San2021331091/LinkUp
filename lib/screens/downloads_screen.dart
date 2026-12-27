import 'dart:io';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:vibely/services/video_download_service.dart';
import 'package:video_player/video_player.dart';

class DownloadsScreen extends StatefulWidget {
  const DownloadsScreen({super.key});

  @override
  State<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends State<DownloadsScreen> {
  final VideoDownloadService _downloads = VideoDownloadService.instance;
  late Future<List<DownloadedVideo>> _downloadList;

  @override
  void initState() {
    super.initState();
    _downloadList = _downloads.list();
  }

  Future<void> _refresh() async {
    final refreshed = _downloads.list();
    setState(() => _downloadList = refreshed);
    await refreshed;
  }

  Future<void> _remove(DownloadedVideo video) async {
    await _downloads.remove(video);
    if (mounted) setState(() => _downloadList = _downloads.list());
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF081226),
      appBar: AppBar(
        backgroundColor: const Color(0xFF081226),
        title: Text(
          'Downloads',
          style: GoogleFonts.poppins(fontWeight: FontWeight.w600),
        ),
      ),
      body: FutureBuilder<List<DownloadedVideo>>(
        future: _downloadList,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }

          final videos = snapshot.data ?? const <DownloadedVideo>[];
          if (videos.isEmpty) {
            return RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                children: [
                  SizedBox(height: MediaQuery.sizeOf(context).height * 0.24),
                  const Icon(
                    Icons.download_for_offline_outlined,
                    color: Color(0xFF8DA5CC),
                    size: 54,
                  ),
                  const SizedBox(height: 14),
                  Center(
                    child: Text(
                      'Your saved videos will show up here',
                      style: GoogleFonts.poppins(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Center(
                    child: Text(
                      'Tap the download button on a video to watch it offline.',
                      textAlign: TextAlign.center,
                      style: GoogleFonts.poppins(
                        color: const Color(0xFFB9C5DA),
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
            );
          }

          return RefreshIndicator(
            onRefresh: _refresh,
            child: ListView.separated(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              itemCount: videos.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (context, index) {
                final video = videos[index];
                return Material(
                  color: const Color(0xFF101B33),
                  borderRadius: BorderRadius.circular(18),
                  child: ListTile(
                    onTap: () =>
                        Get.to(() => _DownloadedVideoPlayer(video: video)),
                    contentPadding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
                    leading: Container(
                      width: 52,
                      height: 52,
                      decoration: BoxDecoration(
                        color: const Color(0xFF243D78),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: const Icon(
                        Icons.play_arrow_rounded,
                        color: Colors.white,
                        size: 30,
                      ),
                    ),
                    title: Text(
                      video.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.poppins(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                    subtitle: Text(
                      'Saved ${_dateLabel(video.downloadedAt)}',
                      style: GoogleFonts.poppins(
                        color: const Color(0xFFB9C5DA),
                        fontSize: 11,
                      ),
                    ),
                    trailing: IconButton(
                      tooltip: 'Remove download',
                      onPressed: () => _remove(video),
                      icon: const Icon(
                        Icons.delete_outline_rounded,
                        color: Color(0xFFCAD5E7),
                      ),
                    ),
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }

  String _dateLabel(DateTime date) {
    final local = date.toLocal();
    return '${local.day}/${local.month}/${local.year}';
  }
}

class _DownloadedVideoPlayer extends StatefulWidget {
  const _DownloadedVideoPlayer({required this.video});

  final DownloadedVideo video;

  @override
  State<_DownloadedVideoPlayer> createState() => _DownloadedVideoPlayerState();
}

class _DownloadedVideoPlayerState extends State<_DownloadedVideoPlayer> {
  late final VideoPlayerController _controller;
  late final Future<void> _initialized;

  @override
  void initState() {
    super.initState();
    _controller = VideoPlayerController.file(File(widget.video.path));
    _initialized = _controller.initialize().then((_) {
      _controller
        ..setLooping(true)
        ..play();
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: Text(widget.video.title),
        backgroundColor: Colors.black,
      ),
      body: Center(
        child: FutureBuilder<void>(
          future: _initialized,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const CircularProgressIndicator();
            }
            if (!_controller.value.isInitialized) {
              return const Text(
                'This saved video could not be opened.',
                style: TextStyle(color: Colors.white),
              );
            }
            return GestureDetector(
              onTap: () {
                setState(() {
                  _controller.value.isPlaying
                      ? _controller.pause()
                      : _controller.play();
                });
              },
              child: AspectRatio(
                aspectRatio: _controller.value.aspectRatio,
                child: VideoPlayer(_controller),
              ),
            );
          },
        ),
      ),
    );
  }
}
