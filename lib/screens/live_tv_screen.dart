import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:video_player/video_player.dart';
import 'package:vibely/services/live_tv_service.dart';

/// Live TV as a vertical feed, like the For You / Following
/// screens: full-screen channel, swipe up/down to change channel.
/// Only decode-checked channels are bundled. Playback uses the
/// native player first (same setup as Vibe's Nexo app), with
/// media_kit (mpv) as backup. Only the visible channel plays.
class LiveTvScreen extends StatefulWidget {
  const LiveTvScreen({super.key});

  @override
  State<LiveTvScreen> createState() => _LiveTvScreenState();
}

class _LiveTvScreenState extends State<LiveTvScreen> {
  List<LiveTvChannel> _channels = const [];
  bool _loading = true;
  String? _error;
  String _category = 'all';
  String _query = '';
  bool _searching = false;
  int _current = 0;
  final _pageController = PageController();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final channels = await LiveTvService.loadChannels();
      if (!mounted) return;
      setState(() {
        _channels = channels;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load the channel list. ($e)';
      });
    }
  }

  Map<String, int> get _counts {
    final counts = <String, int>{};
    for (final channel in _channels) {
      counts[channel.category] = (counts[channel.category] ?? 0) + 1;
    }
    return counts;
  }

  List<LiveTvChannel> get _visible {
    final query = _query.trim().toLowerCase();
    return _channels.where((channel) {
      if (_category != 'all' && channel.category != _category) return false;
      if (query.isNotEmpty && !channel.name.toLowerCase().contains(query)) {
        return false;
      }
      return true;
    }).toList();
  }

  void _resetFeed() {
    _current = 0;
    if (_pageController.hasClients) {
      _pageController.jumpToPage(0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final counts = _counts;
    final visible = _visible;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (_loading)
            const Center(
              child: CircularProgressIndicator(color: Color(0xFF60A5FA)),
            )
          else if (_error != null)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: GoogleFonts.poppins(color: Colors.white60),
                ),
              ),
            )
          else if (visible.isEmpty)
            Center(
              child: Text(
                'No channels found.',
                style: GoogleFonts.poppins(color: Colors.white60),
              ),
            )
          else
            PageView.builder(
              controller: _pageController,
              scrollDirection: Axis.vertical,
              itemCount: visible.length,
              onPageChanged: (index) => setState(() => _current = index),
              itemBuilder: (context, index) => _LiveTvPage(
                key: ValueKey(
                  '${visible[index].category}-${visible[index].name}-$index',
                ),
                channel: visible[index],
                isActive: index == _current,
              ),
            ),
          // Top overlay: back, title, search, category chips.
          SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    IconButton(
                      icon: const Icon(
                        Icons.arrow_back_rounded,
                        color: Colors.white,
                      ),
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                    Text(
                      'Live Streaming',
                      style: GoogleFonts.poppins(
                        color: Colors.white,
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      icon: Icon(
                        _searching
                            ? Icons.close_rounded
                            : Icons.search_rounded,
                        color: Colors.white,
                      ),
                      onPressed: () => setState(() {
                        _searching = !_searching;
                        if (!_searching) {
                          _query = '';
                          _resetFeed();
                        }
                      }),
                    ),
                  ],
                ),
                if (_searching)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: TextField(
                      autofocus: true,
                      onChanged: (value) => setState(() {
                        _query = value;
                        _resetFeed();
                      }),
                      style: const TextStyle(color: Colors.white),
                      decoration: InputDecoration(
                        hintText: 'Search channels',
                        hintStyle: const TextStyle(color: Colors.white38),
                        prefixIcon: const Icon(
                          Icons.search,
                          color: Colors.white54,
                        ),
                        filled: true,
                        fillColor: Colors.white.withValues(alpha: 0.12),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                SizedBox(
                  height: 44,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    children: [
                      _chip('all', 'All (${_channels.length})'),
                      for (final entry
                          in LiveTvService.categoryLabels.entries)
                        if ((counts[entry.key] ?? 0) > 0)
                          _chip(entry.key, '${entry.value} (${counts[entry.key]})'),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _chip(String value, String label) {
    final selected = _category == value;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        label: Text(label),
        selected: selected,
        showCheckmark: false,
        onSelected: (_) => setState(() {
          _category = value;
          _resetFeed();
        }),
        labelStyle: GoogleFonts.poppins(
          color: selected ? Colors.white : Colors.white70,
          fontSize: 13,
          fontWeight: FontWeight.w600,
        ),
        selectedColor: const Color(0xFFE53935),
        backgroundColor: Colors.black.withValues(alpha: 0.45),
        side: BorderSide.none,
      ),
    );
  }
}

/// One full-screen channel in the feed. Plays only while it is the
/// visible page; swiping away stops and releases the player.
class _LiveTvPage extends StatefulWidget {
  const _LiveTvPage({super.key, required this.channel, required this.isActive});

  final LiveTvChannel channel;
  final bool isActive;

  @override
  State<_LiveTvPage> createState() => _LiveTvPageState();
}

class _LiveTvPageState extends State<_LiveTvPage> {
  VideoPlayerController? _exo;
  Player? _player;
  VideoController? _videoController;
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  bool _usingMediaKit = false;
  bool _failed = false;
  bool _playing = false;
  bool _muted = false;
  String _status = 'Connecting...';
  String _lastError = '';
  String _debugInfo = '';
  Timer? _watchdog;
  int _attempt = 0;

  @override
  void initState() {
    super.initState();
    if (widget.isActive) _start();
  }

  @override
  void didUpdateWidget(_LiveTvPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !oldWidget.isActive) {
      _start();
    } else if (!widget.isActive && oldWidget.isActive) {
      _stop();
    }
  }

  @override
  void dispose() {
    _attempt++;
    _watchdog?.cancel();
    for (final sub in _subscriptions) {
      unawaited(sub.cancel());
    }
    unawaited(_exo?.dispose());
    unawaited(_player?.dispose());
    super.dispose();
  }

  void _stop() {
    _attempt++;
    _watchdog?.cancel();
    for (final sub in _subscriptions) {
      unawaited(sub.cancel());
    }
    _subscriptions.clear();
    final exo = _exo;
    final player = _player;
    _exo = null;
    _player = null;
    _videoController = null;
    _usingMediaKit = false;
    _playing = false;
    unawaited(exo?.dispose());
    unawaited(player?.dispose());
    if (mounted) setState(() {});
  }

  // Native player first, exactly like Vibe's Nexo app where m3u8
  // playback works: plain VideoPlayerController.networkUrl with an
  // HLS format hint, no added user-agent, no extra options.
  void _start() {
    final attempt = ++_attempt;
    _usingMediaKit = false;
    _failed = false;
    _playing = false;
    _status = 'Connecting...';
    _lastError = '';
    _debugInfo = '';
    final uri = Uri.parse(widget.channel.url);
    final controller = VideoPlayerController.networkUrl(
      uri,
      httpHeaders: widget.channel.headers,
      formatHint: uri.path.toLowerCase().contains('.m3u8')
          ? VideoFormat.hls
          : null,
    );
    _exo = controller;
    controller.addListener(() => _onExoValue(attempt, controller));
    unawaited(_initExo(controller, attempt));
    if (mounted) setState(() {});
  }

  Future<void> _initExo(VideoPlayerController controller, int attempt) async {
    try {
      await controller.initialize().timeout(const Duration(minutes: 1));
      if (!mounted || attempt != _attempt || !widget.isActive) return;
      await controller.setVolume(_muted ? 0 : 1);
      await controller.play();
      if (mounted) setState(() {});
    } catch (error) {
      debugPrint('LiveTV native player failed: $error');
      if (!mounted || attempt != _attempt || _playing || !widget.isActive) {
        return;
      }
      _lastError = 'Native: $error';
      _fallbackToMediaKit(attempt);
    }
  }

  void _onExoValue(int attempt, VideoPlayerController controller) {
    if (!mounted || attempt != _attempt || _usingMediaKit) return;
    final value = controller.value;
    final size = value.size;
    final debug =
        'video ${size.width.toInt()}x${size.height.toInt()} · '
        'initialized ${value.isInitialized} · buffering ${value.isBuffering}';
    if (debug != _debugInfo) {
      setState(() => _debugInfo = debug);
    }
    if (value.hasError && !_playing) {
      debugPrint('LiveTV native player error: ${value.errorDescription}');
      _lastError = 'Native: ${value.errorDescription}';
      _fallbackToMediaKit(attempt);
      return;
    }
    if (value.isPlaying && !_playing) {
      setState(() {
        _playing = true;
        _failed = false;
        _status = 'Playing';
      });
    } else if (value.isInitialized && !_playing && _status != 'Buffering...') {
      setState(() => _status = 'Buffering...');
    }
  }

  // Backup: media_kit (mpv), software rendering for the emulator.
  void _fallbackToMediaKit(int attempt) {
    if (!mounted || attempt != _attempt || _usingMediaKit || !widget.isActive) {
      return;
    }
    final exo = _exo;
    _exo = null;
    unawaited(exo?.dispose());
    final player = Player();
    _player = player;
    _videoController = VideoController(
      player,
      configuration: const VideoControllerConfiguration(
        enableHardwareAcceleration: false,
        hwdec: 'no',
      ),
    );
    _subscriptions.add(
      player.stream.playing.listen((playing) {
        if (!mounted || attempt != _attempt || !playing || _playing) return;
        _watchdog?.cancel();
        setState(() {
          _playing = true;
          _failed = false;
          _status = 'Playing';
        });
      }),
    );
    _subscriptions.add(
      player.stream.videoParams.listen((params) {
        if (!mounted || attempt != _attempt) return;
        setState(
          () => _debugInfo =
              'video ${params.w}x${params.h} · tracks '
              'v${player.state.tracks.video.length}/'
              'a${player.state.tracks.audio.length}',
        );
      }),
    );
    _subscriptions.add(
      player.stream.error.listen((error) {
        if (!mounted || attempt != _attempt || _playing) return;
        debugPrint('LiveTV media_kit error: $error');
        _fail(attempt, 'Player: $error');
      }),
    );
    setState(() {
      _usingMediaKit = true;
      _status = 'Trying backup player...';
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || attempt != _attempt || !widget.isActive) return;
      unawaited(_open(player, attempt));
    });
    _watchdog?.cancel();
    _watchdog = Timer(const Duration(minutes: 1), () {
      if (!mounted || attempt != _attempt || _playing) return;
      _fail(attempt, 'Player: timed out after 1 minute');
    });
  }

  Future<void> _open(Player player, int attempt) async {
    try {
      await player.open(
        Media(
          widget.channel.url,
          httpHeaders: {
            'User-Agent':
                'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 '
                'Chrome/124 Mobile Safari/537.36',
            ...widget.channel.headers,
          },
        ),
      );
      await player.setVolume(_muted ? 0 : 100);
    } catch (error) {
      debugPrint('LiveTV media_kit open failed: $error');
      if (!mounted || attempt != _attempt || _playing) return;
      _fail(attempt, 'Player: $error');
    }
  }

  void _fail(int attempt, String error) {
    if (!mounted || attempt != _attempt) return;
    _watchdog?.cancel();
    setState(() {
      _lastError = '$_lastError  $error';
      _failed = true;
      _status = 'Not responding';
    });
  }

  Future<void> _retry() async {
    _stop();
    if (!mounted) return;
    _start();
  }

  void _toggleMute() {
    setState(() => _muted = !_muted);
    unawaited(_exo?.setVolume(_muted ? 0 : 1));
    unawaited(_player?.setVolume(_muted ? 0 : 100));
  }

  Widget _videoArea() {
    if (_failed) return _failedView();
    if (_usingMediaKit) {
      final controller = _videoController;
      if (controller == null) return _loadingView();
      return Stack(
        fit: StackFit.expand,
        children: [
          Video(
            controller: controller,
            controls: NoVideoControls,
            fit: BoxFit.contain,
            width: double.infinity,
            height: double.infinity,
            fill: Colors.black,
          ),
          if (!_playing) _loadingView(),
        ],
      );
    }
    final exo = _exo;
    if (exo == null || !exo.value.isInitialized) return _loadingView();
    return Center(
      child: AspectRatio(
        aspectRatio: exo.value.aspectRatio > 0 ? exo.value.aspectRatio : 16 / 9,
        child: VideoPlayer(exo),
      ),
    );
  }

  Widget _loadingView() {
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(color: Color(0xFF60A5FA)),
            const SizedBox(height: 12),
            Text(
              _status,
              style: GoogleFonts.poppins(color: Colors.white60, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }

  Widget _failedView() {
    return ColoredBox(
      color: const Color(0xFF0B1120),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.tv_off_rounded, color: Colors.white38, size: 44),
              const SizedBox(height: 12),
              Text(
                'This channel is not responding right now.',
                textAlign: TextAlign.center,
                style: GoogleFonts.poppins(color: Colors.white70),
              ),
              const SizedBox(height: 14),
              OutlinedButton.icon(
                onPressed: _retry,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Try again'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _logo() {
    final logo = widget.channel.logo.trim();
    Widget fallback() => Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.12),
        shape: BoxShape.circle,
      ),
      child: const Icon(Icons.live_tv_rounded, color: Colors.white70),
    );
    if (!logo.startsWith('http')) return fallback();
    return ClipOval(
      child: Image.network(
        logo,
        width: 44,
        height: 44,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => fallback(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final channel = widget.channel;
    return Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: Colors.black, child: _videoArea()),
        // Bottom overlay like the video feed: logo, name, LIVE.
        Positioned(
          left: 16,
          right: 76,
          bottom: 24,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  _logo(),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      channel.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.poppins(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFE53935),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      'LIVE',
                      style: GoogleFonts.poppins(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '${LiveTvService.categoryLabels[channel.category] ?? channel.category} channel · $_status',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.poppins(color: Colors.white70),
                    ),
                  ),
                ],
              ),
              if (_debugInfo.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  _debugInfo,
                  style: GoogleFonts.poppins(
                    color: Colors.white38,
                    fontSize: 12,
                  ),
                ),
              ],
              if (_lastError.isNotEmpty && !_playing) ...[
                const SizedBox(height: 6),
                SelectableText(
                  _lastError,
                  style: GoogleFonts.poppins(
                    color: Colors.white70,
                    fontSize: 13,
                  ),
                ),
              ],
            ],
          ),
        ),
        // Right-side actions like the video feed.
        Positioned(
          right: 12,
          bottom: 24,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: _muted ? 'Unmute' : 'Mute',
                onPressed: _toggleMute,
                icon: Icon(
                  _muted
                      ? Icons.volume_off_rounded
                      : Icons.volume_up_rounded,
                  color: Colors.white,
                  size: 30,
                ),
              ),
              const SizedBox(height: 12),
              IconButton(
                tooltip: 'Retry',
                onPressed: _retry,
                icon: const Icon(
                  Icons.refresh_rounded,
                  color: Colors.white,
                  size: 30,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
