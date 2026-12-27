import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_sound/flutter_sound.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:vibely/models/jamendo_track.dart';
import 'package:vibely/services/jamendo_music_service.dart';

class JamendoTrackPickerSheet extends StatefulWidget {
  const JamendoTrackPickerSheet({super.key});

  @override
  State<JamendoTrackPickerSheet> createState() =>
      _JamendoTrackPickerSheetState();
}

class _JamendoTrackPickerSheetState extends State<JamendoTrackPickerSheet> {
  final TextEditingController _searchController = TextEditingController();

  final JamendoMusicService _musicService = JamendoMusicService();

  final FlutterSoundPlayer _previewPlayer = FlutterSoundPlayer();

  List<JamendoTrack> _tracks = const [];

  String? _errorMessage;

  String? _previewingTrackId;

  String? _loadingPreviewTrackId;

  final Map<String, Uri> _previewUris = {};

  bool _isLoading = false;

  bool _isPreviewPlayerReady = false;

  int _searchRequestId = 0;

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
    unawaited(_openPreviewPlayer());
    // Show popular tracks immediately, before searching.
    unawaited(_search(trending: true));
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchRequestId++;
    _searchController.dispose();
    if (_isPreviewPlayerReady) {
      unawaited(_previewPlayer.closePlayer());
    }
    super.dispose();
  }

  Future<void> _openPreviewPlayer() async {
    try {
      final player = await _previewPlayer.openPlayer();

      if (player == null) {
        throw StateError('Could not initialize the audio preview player.');
      }

      if (!mounted) {
        await _previewPlayer.closePlayer();
        return;
      }

      setState(() => _isPreviewPlayerReady = true);
    } catch (error) {
      _showPreviewError(error);
    }
  }

  Future<void> _togglePreview(JamendoTrack track) async {
    if (!_isPreviewPlayerReady || _loadingPreviewTrackId != null) {
      return;
    }

    final isCurrentTrackPlaying =
        _previewingTrackId == track.id && _previewPlayer.isPlaying;

    setState(() {
      _loadingPreviewTrackId = track.id;
      _previewingTrackId = null;
    });

    try {
      if (isCurrentTrackPlaying) {
        await _previewPlayer.stopPlayer();
        return;
      }

      if (_previewPlayer.isPlaying) {
        await _previewPlayer.stopPlayer();
      }

      final streamUri =
          _previewUris[track.id] ??
          await _musicService.getPreviewStreamUri(track);
      _previewUris[track.id] = streamUri;

      if (!mounted) {
        return;
      }

      await _previewPlayer.startPlayer(
        fromURI: streamUri.toString(),
        whenFinished: () {
          if (mounted) {
            setState(() => _previewingTrackId = null);
          }
        },
      );

      if (mounted) {
        setState(() => _previewingTrackId = track.id);
      }
    } catch (error) {
      _showPreviewError(error);
    } finally {
      if (mounted) {
        setState(() => _loadingPreviewTrackId = null);
      }
    }
  }

  void _showPreviewError(Object error) {
    if (!mounted) {
      return;
    }

    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(
        content: Text('Could not preview this track. Please try again.'),
      ),
    );
  }

  Future<void> _search({bool trending = false}) async {
    final query = trending ? '' : _searchController.text.trim();

    if (!trending && query.length < 2) {
      setState(() {
        _errorMessage = 'Enter at least two characters to search.';
        _tracks = const [];
      });
      return;
    }

    final requestId = ++_searchRequestId;

    setState(() {
      _isLoading = true;
      _errorMessage = null;
      _tracks = const [];
    });

    try {
      final tracks = await _musicService.searchTracks(query);

      if (!mounted || requestId != _searchRequestId) {
        return;
      }

      setState(() {
        _tracks = tracks;

        if (tracks.isEmpty) {
          _errorMessage = 'No downloadable tracks matched. Try another search.';
        }
      });
    } catch (error) {
      if (!mounted || requestId != _searchRequestId) {
        return;
      }

      setState(() {
        _errorMessage = 'Could not search LinkUp Audio: $error';
      });
    } finally {
      if (mounted && requestId == _searchRequestId) {
        setState(() => _isLoading = false);
      }
    }
  }

  String _duration(int seconds) {
    final minutes = seconds ~/ 60;
    final remainingSeconds = (seconds % 60).toString().padLeft(2, '0');

    return '$minutes:$remainingSeconds';
  }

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
                'LinkUp Audio',
                style: GoogleFonts.poppins(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                ),
              ),

              const SizedBox(height: 6),

              Text(
                'Full songs from LinkUp Audio. Tap one to add it to your video.',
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
                        hintText: 'Search LinkUp Audio',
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
                    onPressed: _isLoading ? null : _search,
                    icon: const Icon(Icons.search_rounded),
                    tooltip: 'Search tracks',
                  ),
                ],
              ),

              const SizedBox(height: 14),

              Expanded(
                child: _isLoading
                    ? const Center(
                        child: CircularProgressIndicator(color: Colors.white),
                      )
                    : _tracks.isEmpty
                    ? Center(
                        child: Text(
                          _errorMessage ??
                              'Search LinkUp Audio to discover music.',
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

                          final licenseStatus = track.licenseLabel;
                          final isPreviewing = _previewingTrackId == track.id;
                          final isLoadingPreview =
                              _loadingPreviewTrackId == track.id;

                          return ListTile(
                            onTap: track.isDownloadable
                                ? () => Navigator.of(context).pop(track)
                                : null,

                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 4,
                            ),

                            leading: const CircleAvatar(
                              backgroundColor: Color(0xFF243D78),
                              child: Icon(
                                Icons.music_note_rounded,
                                color: Color(0xFFBBD1FF),
                              ),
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
                              track.isDownloadable
                                  ? '${track.artist} · $licenseStatus'
                                  : '${track.artist} · Preview only',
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
                                    tooltip: isPreviewing
                                        ? 'Stop preview'
                                        : 'Preview ${track.title}',
                                    onPressed:
                                        !_isPreviewPlayerReady ||
                                            _loadingPreviewTrackId != null
                                        ? null
                                        : () => _togglePreview(track),
                                    icon: isLoadingPreview
                                        ? const SizedBox(
                                            width: 18,
                                            height: 18,
                                            child: CircularProgressIndicator(
                                              color: Color(0xFF93C5FD),
                                              strokeWidth: 2,
                                            ),
                                          )
                                        : Icon(
                                            isPreviewing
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
                                      if (track.isDownloadable)
                                        const Icon(
                                          Icons.add_circle_outline_rounded,
                                          color: Color(0xFF93C5FD),
                                          size: 19,
                                        ),
                                      const SizedBox(height: 3),
                                      Text(
                                        _duration(track.durationSeconds),
                                        style: const TextStyle(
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
