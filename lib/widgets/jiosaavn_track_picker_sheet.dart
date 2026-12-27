import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_sound/flutter_sound.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:path_provider/path_provider.dart';
import 'package:vibely/services/linkup_api_service.dart';

/// JioSaavn search through the LinkUp API (GET /v1/music/search).
///
/// JioSaavn has no official public API, so this is search + preview
/// clip only: when a preview URL is available it can be added as the
/// video's music clip, with the track credit kept. Jamendo remains
/// the licensed catalog for full tracks.
class JioSaavnPickResult {
  const JioSaavnPickResult({
    required this.file,
    required this.title,
    required this.credit,
  });

  final File file;
  final String title;
  final String credit;
}

class _Track {
  const _Track({
    required this.id,
    required this.title,
    required this.artist,
    required this.durationSeconds,
    required this.imageUrl,
    required this.previewUrl,
    required this.permalink,
  });

  final String id;
  final String title;
  final String artist;
  final int durationSeconds;
  final String? imageUrl;
  final String? previewUrl;
  final String permalink;

  factory _Track.fromJson(Map<String, dynamic> json) => _Track(
    id: json['id']?.toString() ?? '',
    title: json['title']?.toString() ?? '',
    artist: json['artist']?.toString() ?? 'Unknown artist',
    durationSeconds: (json['duration_seconds'] as num?)?.toInt() ?? 0,
    imageUrl: json['image_url']?.toString(),
    previewUrl: json['preview_url']?.toString(),
    permalink: json['permalink']?.toString() ?? '',
  );
}

class JioSaavnTrackPickerSheet extends StatefulWidget {
  const JioSaavnTrackPickerSheet({super.key});

  @override
  State<JioSaavnTrackPickerSheet> createState() =>
      _JioSaavnTrackPickerSheetState();
}

class _JioSaavnTrackPickerSheetState extends State<JioSaavnTrackPickerSheet> {
  final TextEditingController _searchController = TextEditingController();
  final FlutterSoundPlayer _previewPlayer = FlutterSoundPlayer();
  List<_Track> _tracks = const [];
  String? _error;
  String? _previewingId;
  String? _loadingPreviewId;
  String? _busyId;
  bool _loading = false;
  bool _playerReady = false;
  bool _showingTrending = true;
  final Map<String, File> _previewFiles = {};
  Timer? _debounce;

  /// Live search: results update as letters are typed.
  void _onSearchChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 450), () {
      if (!mounted) return;
      if (value.trim().isEmpty) {
        unawaited(_search(trending: true));
      } else if (value.trim().length >= 2) {
        unawaited(_search());
      }
    });
  }

  @override
  void initState() {
    super.initState();
    unawaited(_openPlayer());
    // Show trending songs immediately, like Facebook, before searching.
    unawaited(_search(trending: true));
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    if (_playerReady) unawaited(_previewPlayer.closePlayer());
    super.dispose();
  }

  Future<void> _openPlayer() async {
    try {
      await _previewPlayer.openPlayer();
      if (mounted) setState(() => _playerReady = true);
    } catch (_) {
      // Preview is optional; picking still works.
    }
  }

  Future<void> _search({bool trending = false}) async {
    final query = trending ? '' : _searchController.text.trim();
    if (!trending && query.length < 2) {
      setState(() => _error = 'Enter at least two characters to search.');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
      _showingTrending = trending;
      _tracks = const [];
    });
    try {
      final result = await LinkUpApiService().get(
        '/v1/music/search',
        queryParameters: {'source': 'jiosaavn', 'q': query},
      );
      final raw = result['tracks'];
      final tracks = raw is List
          ? raw
                .whereType<Map>()
                .map((row) => _Track.fromJson(Map<String, dynamic>.from(row)))
                .where((track) => track.id.isNotEmpty)
                .toList()
          : <_Track>[];
      // Playable previews first, so the play button always works.
      tracks.sort((a, b) {
        final aHas = (a.previewUrl ?? '').isNotEmpty;
        final bHas = (b.previewUrl ?? '').isNotEmpty;
        return aHas == bHas ? 0 : (aHas ? -1 : 1);
      });
      if (!mounted) return;
      setState(() {
        _tracks = tracks;
        if (tracks.isEmpty) _error = 'No LinkUp Music tracks matched.';
      });
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'Could not search LinkUp Music: $error');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _togglePreview(_Track track) async {
    final rawUrl = track.previewUrl;
    if (rawUrl == null || rawUrl.isEmpty) return;
    if (!_playerReady) await _openPlayer();
    if (!_playerReady) return;
    final url = rawUrl.replaceFirst('http://', 'https://');
    try {
      if (_previewingId == track.id && _previewPlayer.isPlaying) {
        await _previewPlayer.stopPlayer();
        if (mounted) setState(() => _previewingId = null);
        return;
      }
      if (_previewPlayer.isPlaying) await _previewPlayer.stopPlayer();
      if (mounted) setState(() => _loadingPreviewId = track.id);
      var file = _previewFiles[track.id];
      if (file == null || !await file.exists() || await file.length() == 0) {
        final directory = await getTemporaryDirectory();
        final extension = url.toLowerCase().contains('.mp3') ? 'mp3' : 'mp4';
        file = File(
          '${directory.path}${Platform.pathSeparator}jiosaavn_preview_${track.id}.$extension',
        );
        await Dio().download(url, file.path);
        if (!await file.exists() || await file.length() == 0) {
          throw StateError('The preview clip was empty.');
        }
        _previewFiles[track.id] = file;
      }
      await _previewPlayer.startPlayer(
        fromURI: file.path,
        codec: file.path.endsWith('.mp3') ? Codec.mp3 : Codec.aacMP4,
        whenFinished: () {
          if (mounted) setState(() => _previewingId = null);
        },
      );
      if (mounted) setState(() => _previewingId = track.id);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not preview this track. Please try again.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _loadingPreviewId = null);
    }
  }

  Future<void> _pick(_Track track) async {
    final url = track.previewUrl;
    if (url == null || url.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'This track has no preview clip to add. Try another track or LinkUp Audio.',
          ),
        ),
      );
      return;
    }
    setState(() => _busyId = track.id);
    try {
      final directory = await getTemporaryDirectory();
      final file = File(
        '${directory.path}${Platform.pathSeparator}'
        'jiosaavn_${track.id}_${DateTime.now().millisecondsSinceEpoch}.mp3',
      );
      await Dio().download(url, file.path);
      if (!await file.exists() || await file.length() == 0) {
        throw StateError('The preview clip was empty.');
      }
      if (!mounted) return;
      Navigator.of(context).pop(
        JioSaavnPickResult(
          file: file,
          title: track.title,
          credit: '${track.title} by ${track.artist}',
        ),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not add this track. Please try again.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  String _duration(int seconds) =>
      '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + bottomInset),
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.72,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'LinkUp Music',
                style: GoogleFonts.poppins(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Trending songs on LinkUp Music. Add a preview clip to '
                'your video, or use LinkUp Audio for full songs.',
                style: GoogleFonts.poppins(
                  color: const Color(0xFFBAC7DF),
                  fontSize: 12,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _searchController,
                      textInputAction: TextInputAction.search,
                      onChanged: _onSearchChanged,
                      onSubmitted: (_) => _search(),
                      style: const TextStyle(color: Colors.white),
                      decoration: InputDecoration(
                        hintText: 'Search LinkUp Music',
                        prefixIcon: const Icon(Icons.search_rounded),
                        filled: true,
                        fillColor: Colors.white.withValues(alpha: 0.07),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  IconButton.filled(
                    onPressed: _loading ? null : _search,
                    icon: const Icon(Icons.search_rounded),
                    tooltip: 'Search tracks',
                  ),
                ],
              ),
              const SizedBox(height: 14),
              if (_showingTrending && _tracks.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    'Trending on LinkUp Music',
                    style: GoogleFonts.poppins(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              Expanded(
                child: _loading
                    ? const Center(
                        child: CircularProgressIndicator(color: Colors.white),
                      )
                    : _tracks.isEmpty
                    ? Center(
                        child: Text(
                          _error ?? 'Search LinkUp Music to discover songs.',
                          textAlign: TextAlign.center,
                          style: GoogleFonts.poppins(
                            color: const Color(0xFFBAC7DF),
                            fontSize: 13,
                          ),
                        ),
                      )
                    : ListView.separated(
                        itemCount: _tracks.length,
                        separatorBuilder: (_, _) =>
                            const Divider(color: Colors.white12, height: 1),
                        itemBuilder: (context, index) {
                          final track = _tracks[index];
                          final hasPreview =
                              (track.previewUrl ?? '').isNotEmpty;
                          return ListTile(
                            onTap: _busyId == null ? () => _pick(track) : null,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 4,
                            ),
                            leading: CircleAvatar(
                              backgroundColor: const Color(0xFF243D78),
                              backgroundImage: (track.imageUrl ?? '').isNotEmpty
                                  ? NetworkImage(track.imageUrl!)
                                  : null,
                              child: (track.imageUrl ?? '').isEmpty
                                  ? const Icon(
                                      Icons.music_note_rounded,
                                      color: Color(0xFFBBD1FF),
                                    )
                                  : null,
                            ),
                            title: Text(
                              track.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Text(
                              hasPreview
                                  ? '${track.artist} · preview clip'
                                  : '${track.artist} · no preview clip',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Color(0xFFBAC7DF),
                                fontSize: 11,
                              ),
                            ),
                            trailing: SizedBox(
                              width: 92,
                              child: Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  IconButton(
                                    tooltip: 'Preview ${track.title}',
                                    onPressed: hasPreview && _playerReady
                                        ? () => _togglePreview(track)
                                        : null,
                                    icon: _loadingPreviewId == track.id
                                        ? const SizedBox(
                                            width: 20,
                                            height: 20,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          )
                                        : Icon(
                                            _previewingId == track.id
                                                ? Icons.stop_circle_outlined
                                                : Icons
                                                      .play_circle_outline_rounded,
                                            color: const Color(0xFF93C5FD),
                                            size: 22,
                                          ),
                                  ),
                                  Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      if (_busyId == track.id)
                                        const SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      else
                                        const Icon(
                                          Icons.add_circle_outline_rounded,
                                          color: Color(0xFF93C5FD),
                                          size: 19,
                                        ),
                                      const SizedBox(height: 3),
                                      // The API duration is the full
                                      // song, but only a short preview
                                      // clip plays. Showing 5:29 would
                                      // mislead, so label it honestly.
                                      const Text(
                                        'preview',
                                        style: TextStyle(
                                          color: Color(0xFFBAC7DF),
                                          fontSize: 10,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
