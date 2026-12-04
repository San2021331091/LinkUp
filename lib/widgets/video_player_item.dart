import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:vibely/controller/video_feed_controller.dart';
import 'package:vibely/widgets/instertitial_widget.dart';
import 'package:vibely/widgets/rewarded_ad_widget.dart';
import 'package:video_player/video_player.dart';

class _VideoProgressState {
  final Duration position;
  final Duration duration;
  final bool isBuffering;
  final bool isPlaying;

  const _VideoProgressState({
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.isBuffering = false,
    this.isPlaying = false,
  });
}

class VideoPlayerItem extends StatefulWidget {
  final String videoUrl;
  final String videoId;
  final String? thumbnailUrl;
  final bool isActive;
  final bool isMuted;
  final bool isPausedExternally;
  final bool showProgressBar;
  final bool previewOnly;
  final VoidCallback? onDoubleTapLike;
  final VoidCallback? onPreviewTap;
  final VoidCallback? onVideoCompleted;

  const VideoPlayerItem({
    super.key,
    required this.videoUrl,
    required this.videoId,
    this.thumbnailUrl,
    this.isActive = true,
    this.isMuted = false,
    this.isPausedExternally = false,
    this.showProgressBar = false,
    this.previewOnly = false,
    this.onDoubleTapLike,
    this.onPreviewTap,
    this.onVideoCompleted,
  });

  @override
  State<VideoPlayerItem> createState() => _VideoPlayerItemState();
}

class _VideoPlayerItemState extends State<VideoPlayerItem>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  VideoPlayerController? _controller;
  final ValueNotifier<_VideoProgressState> _progressNotifier = ValueNotifier(
    const _VideoProgressState(),
  );

  bool _isInitialized = false;
  bool _hasError = false;
  bool _isDisposed = false;
  bool _userPaused = false;
  bool _videoEndHandled = false;
  bool _viewTracked = false;
  bool _videoAdBreakHandled = false;
  bool _isVideoAdBreakInProgress = false;
  bool _isScrubbing = false;
  double _scrubFraction = 0.0;
  bool _showPlayPulse = false;
  Timer? _playPulseTimer;

  // Double-tap heart burst animation.
  late final AnimationController _heartAnimController;
  late final Animation<double> _heartScale;
  late final Animation<double> _heartOpacity;
  Offset _lastDoubleTapLocal = Offset.zero;
  Offset? _doubleTapHeartPosition;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _heartAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 650),
    );
    _heartScale = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween(
          begin: 0.4,
          end: 1.3,
        ).chain(CurveTween(curve: Curves.easeOutBack)),
        weight: 45,
      ),
      TweenSequenceItem(tween: Tween(begin: 1.3, end: 1.0), weight: 25),
      TweenSequenceItem(tween: Tween(begin: 1.0, end: 1.15), weight: 30),
    ]).animate(_heartAnimController);

    _heartOpacity = TweenSequence<double>([
      TweenSequenceItem(tween: Tween(begin: 0.0, end: 1.0), weight: 20),
      TweenSequenceItem(tween: ConstantTween(1.0), weight: 45),
      TweenSequenceItem(tween: Tween(begin: 1.0, end: 0.0), weight: 35),
    ]).animate(_heartAnimController);

    _heartAnimController.addStatusListener((status) {
      if (status == AnimationStatus.completed && mounted) {
        setState(() => _doubleTapHeartPosition = null);
      }
    });

    if (!widget.previewOnly) {
      InterstitialAdWidget.loadAd();
      RewardedAdWidget.loadAd();
      _initializeVideo();
    }
  }

  @override
  void didUpdateWidget(covariant VideoPlayerItem oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (widget.previewOnly != oldWidget.previewOnly ||
        (!widget.previewOnly && widget.videoUrl != oldWidget.videoUrl)) {
      _disposeController();
      _userPaused = false;
      _videoEndHandled = false;
      _viewTracked = false;
      _videoAdBreakHandled = false;
      _isVideoAdBreakInProgress = false;
      if (!widget.previewOnly) {
        InterstitialAdWidget.loadAd();
        RewardedAdWidget.loadAd();
        _initializeVideo();
      }
      return;
    }

    if (widget.isMuted != oldWidget.isMuted && _isInitialized) {
      _controller?.setVolume(widget.isMuted ? 0.0 : 1.0);
    }

    if (widget.isActive != oldWidget.isActive ||
        widget.isPausedExternally != oldWidget.isPausedExternally) {
      if (!widget.isActive) {
        // Reset manual pause when leaving a page so revisiting auto-plays cleanly.
        _userPaused = false;
      }
      if (widget.isActive &&
          !oldWidget.isActive &&
          _videoEndHandled &&
          _controller != null) {
        _videoEndHandled = false;
        unawaited(
          _controller!.seekTo(Duration.zero).then((_) => _syncPlayback()),
        );
        return;
      }
      _syncPlayback();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_controller == null || !_isInitialized) return;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      _controller?.pause();
    } else if (state == AppLifecycleState.resumed) {
      _syncPlayback();
    }
  }

  Future<void> _initializeVideo() async {
    final trimmedUrl = widget.videoUrl.trim();
    if (trimmedUrl.isEmpty) {
      if (mounted) {
        setState(() {
          _hasError = true;
          _isInitialized = false;
        });
      }
      return;
    }

    if (mounted) {
      setState(() {
        _hasError = false;
        _isInitialized = false;
      });
    }

    VideoPlayerController? nextController;
    try {
      final uri = Uri.tryParse(trimmedUrl);
      if (uri == null || !uri.hasScheme) {
        throw ArgumentError('Invalid video URL');
      }

      nextController = VideoPlayerController.networkUrl(
        uri,
        // Keep video on Flutter's texture surface. Android platform views can
        // render black when clipped and scaled inside the full-screen reel
        // layout while playback time continues to advance.
        viewType: VideoViewType.textureView,
      );
      await nextController.initialize();

      if (_isDisposed || !mounted) {
        await nextController.dispose();
        return;
      }

      await nextController.setLooping(false);
      await nextController.setVolume(widget.isMuted ? 0.0 : 1.0);

      nextController.addListener(_videoListener);
      _controller = nextController;
      _isInitialized = true;
      _hasError = false;
      _videoEndHandled = false;

      _progressNotifier.value = _VideoProgressState(
        position: nextController.value.position,
        duration: nextController.value.duration,
        isBuffering: nextController.value.isBuffering,
        isPlaying: nextController.value.isPlaying,
      );

      await _syncPlayback();
      if (mounted) setState(() {});
    } catch (e) {
      debugPrint("Video initialization error (${widget.videoId}): $e");
      await nextController?.dispose();
      if (mounted && !_isDisposed) {
        setState(() {
          _hasError = true;
          _isInitialized = false;
        });
      }
    }
  }

  Future<void> _syncPlayback() async {
    final ctrl = _controller;
    if (ctrl == null || !_isInitialized || _hasError) return;

    final shouldPlay = widget.isActive &&
        !widget.isPausedExternally &&
        !_userPaused &&
        !_isVideoAdBreakInProgress;

    if (shouldPlay && !ctrl.value.isPlaying) {
      await ctrl.play();
    } else if (!shouldPlay && ctrl.value.isPlaying) {
      await ctrl.pause();
    }
  }

  void _videoListener() {
    final ctrl = _controller;
    if (ctrl == null || !ctrl.value.isInitialized || _isDisposed) return;

    final value = ctrl.value;
    final position = value.position;
    final duration = value.duration;

    _progressNotifier.value = _VideoProgressState(
      position: _isScrubbing ? _progressNotifier.value.position : position,
      duration: duration,
      isBuffering: value.isBuffering,
      isPlaying: value.isPlaying,
    );

    // Count view after 3 seconds watched.
    if (!_viewTracked && position.inSeconds >= 3) {
      _viewTracked = true;
      if (Get.isRegistered<VideoFeedController>()) {
        Get.find<VideoFeedController>().incrementView(widget.videoId);
      }
    }

    final isLongVideo = duration > const Duration(seconds: 60);
    final adBreakPosition = isLongVideo
        ? Duration(milliseconds: duration.inMilliseconds ~/ 2)
        : Duration(
            milliseconds: (duration.inMilliseconds - 500)
                .clamp(0, duration.inMilliseconds)
                .toInt(),
          );
    if (!_videoAdBreakHandled &&
        !_isVideoAdBreakInProgress &&
        widget.isActive &&
        !widget.isPausedExternally &&
        !_userPaused &&
        value.isPlaying &&
        duration > Duration.zero &&
        position >= adBreakPosition) {
      _videoAdBreakHandled = true;
      unawaited(_runVideoAdBreak(atVideoEnd: !isLongVideo));
      return;
    }

    if (duration.inMilliseconds > 0 &&
        position < duration - const Duration(milliseconds: 250)) {
      _videoEndHandled = false;
    }

    // Advance after an end-of-clip ad. Non-feed players and the last loaded
    // feed item keep the previous looping behavior.
    if (!_isVideoAdBreakInProgress &&
        !_videoEndHandled &&
        value.isCompleted &&
        widget.isActive &&
        !widget.isPausedExternally &&
        !_userPaused) {
      _videoEndHandled = true;
      final onVideoCompleted = widget.onVideoCompleted;
      if (onVideoCompleted != null) {
        onVideoCompleted();
      } else {
        unawaited(
          ctrl.seekTo(Duration.zero).then((_) async {
            if (mounted &&
                !_isDisposed &&
                widget.isActive &&
                !widget.isPausedExternally &&
                !_userPaused) {
              _videoEndHandled = false;
              await ctrl.play();
            }
          }),
        );
      }
    }
  }

  Future<void> _runVideoAdBreak({required bool atVideoEnd}) async {
    final controller = _controller;
    if (controller == null || _isVideoAdBreakInProgress) return;

    _isVideoAdBreakInProgress = true;
    try {
      await controller.pause();
      await InterstitialAdWidget.showAd();

      if (mounted && !_isDisposed && widget.isActive) {
        await _offerRewardedAd();
      }
    } catch (error) {
      debugPrint('Video ad break failed (${widget.videoId}): $error');
    } finally {
      _isVideoAdBreakInProgress = false;
      final currentController = _controller;
      if (mounted && !_isDisposed && currentController != null) {
        try {
          if (atVideoEnd &&
              widget.isActive &&
              !widget.isPausedExternally &&
              !_userPaused) {
            final onVideoCompleted = widget.onVideoCompleted;
            if (onVideoCompleted != null) {
              _videoEndHandled = true;
              onVideoCompleted();
              return;
            }
            await currentController.seekTo(Duration.zero);
            _videoEndHandled = false;
          }
          await _syncPlayback();
        } catch (error) {
          debugPrint('Could not resume video after its ad break: $error');
        }
      }
    }
  }

  Future<void> _offerRewardedAd() async {
    if (!RewardedAdWidget.isReady.value || !mounted || !widget.isActive) return;

    final watchAd = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: const Color(0xFF111827),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 18, 22, 22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Watch a rewarded ad?',
                style: Theme.of(sheetContext).textTheme.titleLarge?.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Choose to watch a rewarded ad. Every 1,000 verified ads earn 5 coins; you can skip it.',
                style: TextStyle(color: Color(0xFFD1D5DB), height: 1.4),
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(
                    child: TextButton(
                      onPressed: () => Navigator.of(sheetContext).pop(false),
                      child: const Text('Skip'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton(
                      onPressed: () => Navigator.of(sheetContext).pop(true),
                      child: const Text('Watch ad'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );

    if (watchAd != true || !mounted || _isDisposed) return;
    await RewardedAdWidget.showAdAndWait(() {
      if (mounted) {
        Get.snackbar(
          'Reward earned',
          'Your ad view is being verified. Every 1,000 verified ads earn 5 coins.',
          snackPosition: SnackPosition.BOTTOM,
        );
      }
    });
  }

  void _disposeController() {
    _controller?.removeListener(_videoListener);
    _controller?.dispose();
    _controller = null;
    _isInitialized = false;
  }

  @override
  void dispose() {
    _isDisposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _playPulseTimer?.cancel();
    _heartAnimController.dispose();
    _progressNotifier.dispose();
    _disposeController();
    super.dispose();
  }

  void _togglePlayPause() {
    if (!_isInitialized || _controller == null) return;

    setState(() {
      _userPaused = !_userPaused;
      if (!_userPaused) {
        _showPlayPulse = true;
        _playPulseTimer?.cancel();
        _playPulseTimer = Timer(const Duration(milliseconds: 550), () {
          if (mounted) setState(() => _showPlayPulse = false);
        });
      } else {
        _showPlayPulse = false;
      }
    });

    _syncPlayback();
  }

  void _handleDoubleTap() {
    widget.onDoubleTapLike?.call();
    setState(() {
      _doubleTapHeartPosition = _lastDoubleTapLocal;
    });
    _heartAnimController.forward(from: 0.0);
  }

  String _formatDuration(Duration d) {
    final totalSeconds = d.inSeconds;
    final minutes = totalSeconds ~/ 60;
    final seconds = totalSeconds % 60;
    return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    if (widget.previewOnly) {
      return _buildPreviewTile();
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _hasError
          ? _initializeVideo
          : (_isInitialized ? _togglePlayPause : null),
      onDoubleTapDown: (details) => _lastDoubleTapLocal = details.localPosition,
      onDoubleTap: widget.onDoubleTapLike != null ? _handleDoubleTap : null,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Base black canvas for crisp framing.
          const ColoredBox(color: Colors.black),

          // Video surface or thumbnail / loading / error fallback.
          if (_hasError)
            _buildErrorOverlay()
          else if (_isInitialized && _controller != null)
            _buildResponsiveVideo()
          else
            _buildLoadingPlaceholder(),

          // Buffering indicator while streaming.
          if (_isInitialized && !_hasError)
            ValueListenableBuilder<_VideoProgressState>(
              valueListenable: _progressNotifier,
              builder: (_, state, _) {
                if (!state.isBuffering || _userPaused || !widget.isActive) {
                  return const SizedBox.shrink();
                }
                return const Center(
                  child: SizedBox(
                    width: 40,
                    height: 40,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.5,
                      color: Colors.white70,
                    ),
                  ),
                );
              },
            ),

          // Center play/pause visual feedback.
          if (_isInitialized && !_hasError && (_userPaused || _showPlayPulse))
            Center(
              child: AnimatedOpacity(
                opacity: (_userPaused || _showPlayPulse) ? 1.0 : 0.0,
                duration: const Duration(milliseconds: 200),
                child: Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.45),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.25),
                    ),
                  ),
                  child: Icon(
                    _userPaused
                        ? Icons.play_arrow_rounded
                        : Icons.pause_rounded,
                    color: Colors.white,
                    size: 42,
                  ),
                ),
              ),
            ),

          // Double-tap heart burst.
          if (_doubleTapHeartPosition != null)
            Positioned(
              left: _doubleTapHeartPosition!.dx - 48,
              top: _doubleTapHeartPosition!.dy - 48,
              child: IgnorePointer(
                child: AnimatedBuilder(
                  animation: _heartAnimController,
                  builder: (_, _) => Opacity(
                    opacity: _heartOpacity.value,
                    child: Transform.scale(
                      scale: _heartScale.value,
                      child: const Icon(
                        Icons.favorite_rounded,
                        color: Color(0xFFFF3B5C),
                        size: 96,
                        shadows: [
                          Shadow(color: Colors.black45, blurRadius: 18),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),

          // Sleek bottom progress scrubber bar.
          if (widget.showProgressBar && _isInitialized && !_hasError)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: _buildProgressBar(),
            ),
        ],
      ),
    );
  }

  Widget _buildPreviewTile() {
    final thumb = widget.thumbnailUrl?.trim();
    return GestureDetector(
      onTap: widget.onPreviewTap,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (thumb != null && thumb.isNotEmpty)
            Image.network(
              thumb,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => _buildFallbackThumbnailBox(),
            )
          else
            _buildFallbackThumbnailBox(),
          Positioned(
            bottom: 8,
            right: 8,
            child: Container(
              padding: const EdgeInsets.all(5),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.55),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.play_arrow_rounded,
                color: Colors.white,
                size: 16,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFallbackThumbnailBox() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF1E293B), Color(0xFF0F172A)],
        ),
      ),
      child: const Center(
        child: Icon(
          Icons.smart_display_rounded,
          color: Colors.white24,
          size: 32,
        ),
      ),
    );
  }

  Widget _buildResponsiveVideo() {
    final ctrl = _controller!;
    final rawSize = ctrl.value.size;
    final hasValidDimensions = rawSize.width > 0 && rawSize.height > 0;
    final reportedRatio = ctrl.value.aspectRatio;
    final fallbackRatio = reportedRatio.isFinite && reportedRatio > 0
        ? reportedRatio
        : (9 / 16);
    final videoWidth = hasValidDimensions ? rawSize.width : fallbackRatio * 100;
    final videoHeight = hasValidDimensions ? rawSize.height : 100.0;
    final videoRatio = videoWidth / videoHeight;

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxW = constraints.maxWidth;
        final maxH = constraints.maxHeight;
        final containerRatio = maxH > 0 && maxW > 0 ? maxW / maxH : (9 / 16);

        // Preserve full frame without severe cropping for landscape videos on
        // portrait screens or portrait videos inside wide landscape containers.
        final isMismatchOrientation =
            (videoRatio > 1.05 && containerRatio < 0.95) ||
            (videoRatio < 0.9 && containerRatio > 1.15);

        return FittedBox(
          fit: isMismatchOrientation ? BoxFit.contain : BoxFit.cover,
          alignment: Alignment.center,
          clipBehavior: Clip.hardEdge,
          child: SizedBox(
            width: videoWidth,
            height: videoHeight,
            child: VideoPlayer(ctrl),
          ),
        );
      },
    );
  }

  Widget _buildLoadingPlaceholder() {
    final thumb = widget.thumbnailUrl?.trim();
    return Stack(
      fit: StackFit.expand,
      children: [
        if (thumb != null && thumb.isNotEmpty)
          Image.network(
            thumb,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) =>
                const ColoredBox(color: Color(0xFF090D16)),
          )
        else
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xFF0F172A), Color(0xFF020617)],
              ),
            ),
          ),
        Container(color: Colors.black.withValues(alpha: 0.3)),
        const Center(
          child: SizedBox(
            width: 36,
            height: 36,
            child: CircularProgressIndicator(
              strokeWidth: 2.5,
              color: Color(0xFF60A5FA),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildErrorOverlay() {
    final thumb = widget.thumbnailUrl?.trim();
    return Stack(
      fit: StackFit.expand,
      children: [
        if (thumb != null && thumb.isNotEmpty)
          Image.network(
            thumb,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) =>
                const ColoredBox(color: Color(0xFF090D16)),
          )
        else
          const ColoredBox(color: Color(0xFF090D16)),
        Container(color: Colors.black.withValues(alpha: 0.65)),
        Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.1),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.wifi_off_rounded,
                    color: Colors.white70,
                    size: 30,
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  "Couldn't load video",
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _initializeVideo,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text("Tap to retry"),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    side: BorderSide(
                      color: Colors.white.withValues(alpha: 0.3),
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(24),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildProgressBar() {
    return ValueListenableBuilder<_VideoProgressState>(
      valueListenable: _progressNotifier,
      builder: (context, state, _) {
        final durationMs = state.duration.inMilliseconds;
        final posMs = state.position.inMilliseconds;
        final fraction = durationMs > 0
            ? (_isScrubbing ? _scrubFraction : (posMs / durationMs)).clamp(
                0.0,
                1.0,
              )
            : 0.0;
        final previewPos = Duration(
          milliseconds: (durationMs * fraction).round(),
        );
        final displayedPosition = _isScrubbing ? previewPos : state.position;

        return Container(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 14),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.16),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LayoutBuilder(
                builder: (context, constraints) {
                  final width = constraints.maxWidth;
                  return GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onHorizontalDragStart: (details) {
                      if (durationMs <= 0 || width <= 0) return;
                      setState(() {
                        _isScrubbing = true;
                        _scrubFraction = (details.localPosition.dx / width)
                            .clamp(0.0, 1.0);
                      });
                    },
                    onHorizontalDragUpdate: (details) {
                      if (durationMs <= 0 || width <= 0) return;
                      setState(() {
                        _scrubFraction = (details.localPosition.dx / width)
                            .clamp(0.0, 1.0);
                      });
                    },
                    onHorizontalDragEnd: (_) {
                      if (durationMs <= 0) return;
                      final target = Duration(
                        milliseconds: (durationMs * _scrubFraction).round(),
                      );
                      _controller?.seekTo(target);
                      setState(() => _isScrubbing = false);
                    },
                    onTapUp: (details) {
                      if (durationMs <= 0 || width <= 0) return;
                      final seekFraction = (details.localPosition.dx / width)
                          .clamp(0.0, 1.0);
                      _controller?.seekTo(
                        Duration(
                          milliseconds: (durationMs * seekFraction).round(),
                        ),
                      );
                    },
                    child: SizedBox(
                      height: 28,
                      width: width,
                      child: Stack(
                        alignment: Alignment.centerLeft,
                        children: [
                          Positioned(
                            left: 0,
                            right: 0,
                            child: Container(
                              height: 4,
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.45),
                                borderRadius: BorderRadius.circular(4),
                              ),
                            ),
                          ),
                          Positioned(
                            left: 0,
                            width: width * fraction,
                            child: Container(
                              height: 4,
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(4),
                              ),
                            ),
                          ),
                          Positioned(
                            left: ((width - 14) * fraction).clamp(
                              0.0,
                              (width - 14).clamp(0.0, width),
                            ),
                            child: Container(
                              width: 14,
                              height: 14,
                              decoration: const BoxDecoration(
                                color: Colors.white,
                                shape: BoxShape.circle,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
              Row(
                children: [
                  Text(
                    _formatDuration(displayedPosition),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  if (state.isBuffering)
                    const SizedBox(
                      width: 12,
                      height: 12,
                      child: Padding(
                        padding: EdgeInsets.only(right: 6),
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white70,
                        ),
                      ),
                    ),
                  Text(
                    _formatDuration(state.duration),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}
