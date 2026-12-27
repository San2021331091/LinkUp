import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:share_plus/share_plus.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/controller/comment_controller.dart';
import 'package:vibely/controller/video_feed_controller.dart';
import 'package:vibely/models/video.dart';
import 'package:vibely/screens/profile_screen.dart';
import 'package:vibely/screens/live_stream_screen.dart';
import 'package:vibely/screens/notifications_screen.dart';
import 'package:vibely/services/notification_inbox_service.dart';
import 'package:vibely/services/linkup_deep_link_service.dart';
import 'package:vibely/services/video_download_service.dart';
import 'package:vibely/widgets/comment_sheet.dart';
import 'package:vibely/widgets/engagement_sheet.dart';
import 'package:vibely/widgets/follow_button.dart';
import 'package:vibely/widgets/linkup_ai_widget.dart';
import 'package:vibely/widgets/live_stream_feed_tray.dart';
import 'package:vibely/widgets/profile_icon.dart';
import 'package:vibely/widgets/video_player_item.dart';

enum FeedMode { forYou, following, profile }

class VideoFeedPage extends StatefulWidget {
  final FeedMode mode;
  final VoidCallback? onSwitchToForYou;
  final VoidCallback? onSwitchToFollowing;
  final VoidCallback? onSwitchToDiscover;
  final VoidCallback? onSwitchToUpload;

  /// Profile mode only: this one creator's videos, in profile order.
  /// Swiping/auto-advance stays inside this list and stops at the
  /// last video; other creators never appear here.
  final List<Video>? profileVideos;
  final int profileStartIndex;
  final String? profileTitle;

  const VideoFeedPage({
    super.key,
    required this.mode,
    this.onSwitchToForYou,
    this.onSwitchToFollowing,
    this.onSwitchToDiscover,
    this.onSwitchToUpload,
    this.profileVideos,
    this.profileStartIndex = 0,
    this.profileTitle,
  });

  @override
  State<VideoFeedPage> createState() => _VideoFeedPageState();
}

class _VideoFeedPageState extends State<VideoFeedPage>
    with WidgetsBindingObserver {
  late final VideoFeedController controller;
  late PageController _pageController;
  Worker? _sessionWorker;
  late int _currentPage;
  final Set<String> _expandedCaptions = {};
  String? _watchVideoId;
  DateTime? _watchStartedAt;

  void _flushWatchLog() {
    final videoId = _watchVideoId;
    final startedAt = _watchStartedAt;
    _watchVideoId = null;
    _watchStartedAt = null;
    if (videoId == null || startedAt == null) return;
    final seconds = DateTime.now().difference(startedAt).inMilliseconds / 1000;
    controller.logWatch(videoId, seconds);
  }

  void _startWatchLog(String? videoId) {
    _flushWatchLog();
    _watchVideoId = videoId;
    _watchStartedAt = DateTime.now();
  }

  bool get _isFollowing => widget.mode == FeedMode.following;
  bool get _isProfile => widget.mode == FeedMode.profile;
  List<Video> get _profileVideos => widget.profileVideos ?? const [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    controller = Get.isRegistered<VideoFeedController>()
        ? Get.find<VideoFeedController>()
        : Get.put(VideoFeedController());
    if (!Get.isRegistered<CommentController>()) {
      Get.put(CommentController(), permanent: true);
    }

    _currentPage = _isProfile
        ? widget.profileStartIndex.clamp(
            0,
            _profileVideos.isEmpty ? 0 : _profileVideos.length - 1,
          )
        : _isFollowing
        ? controller.followingPageIndex.value
        : controller.forYouPageIndex.value;
    _pageController = PageController(
      initialPage: _currentPage,
      keepPage: false,
    );
    if (widget.mode == FeedMode.forYou) {
      _sessionWorker = ever(controller.forYouFeedSession, (_) {
        if (!mounted) return;
        _flushWatchLog();
        final previous = _pageController;
        setState(() {
          _currentPage = 0;
          _pageController = PageController(keepPage: false);
        });
        WidgetsBinding.instance.addPostFrameCallback((_) => previous.dispose());
      });
    }

    NotificationInboxService.startListening();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_isProfile) {
        // Fixed list from the profile; nothing to fetch.
      } else if (_isFollowing) {
        controller.fetchFollowingVideos();
      } else {
        controller.fetchVideos();
        // Returning to this tab only updates the new-video badge;
        // the feed itself still changes only on manual refresh.
        unawaited(controller.checkPendingNewVideos());
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && widget.mode == FeedMode.forYou) {
      unawaited(controller.checkPendingNewVideos());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _flushWatchLog();
    _sessionWorker?.dispose();
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _refreshFeed() async {
    if (_isProfile) return;
    if (_isFollowing) {
      await controller.fetchFollowingVideos(forceRefresh: true);
    } else {
      await controller.fetchVideos(forceRefresh: true, manualRefresh: true);
    }
    if (!mounted) return;
    final error = _isFollowing
        ? controller.followingError.value
        : controller.forYouError.value;
    if (error != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(error)));
    } else if (_isFollowing && _pageController.hasClients) {
      _currentPage = 0;
      _pageController.jumpToPage(0);
    }
  }

  Future<void> _openProfile(String userId) async {
    if (userId.isEmpty) return;
    controller.pauseFeedPlayback();
    try {
      await Get.to(() => ProfileScreen(userId: userId));
    } finally {
      if (mounted) controller.resumeFeedPlayback();
    }
  }

  Future<void> _openLiveStream(Map<String, dynamic> stream) async {
    controller.pauseFeedPlayback();
    try {
      await Get.to(() => LiveStreamViewerScreen(stream: stream));
    } finally {
      if (mounted) controller.resumeFeedPlayback();
    }
  }

  Future<void> _openNotifications() async {
    controller.pauseFeedPlayback();
    try {
      await Get.to(
        () => NotificationsScreen(onOpenVideoInForYou: widget.onSwitchToForYou),
      );
    } finally {
      unawaited(NotificationInboxService.refreshUnread());
      if (mounted) controller.resumeFeedPlayback();
    }
  }

  Future<void> _openAiChat() async {
    controller.pauseFeedPlayback();
    try {
      await Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const LinkUpAIView()),
      );
    } finally {
      if (mounted) controller.resumeFeedPlayback();
    }
  }

  void _openComments(Video video, String currentUserId) {
    final vid = video.id;
    if (vid == null || vid.isEmpty) return;
    Get.bottomSheet(
      CommentSheet(videoId: vid, userId: currentUserId),
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
    );
  }

  void _shareVideo(Video video) {
    // Share LinkUp's own link (TikTok-style relink), never the raw
    // Cloudinary file URL. Opening it lands on this post in For You.
    final videoId = video.id?.trim() ?? '';
    if (videoId.isEmpty) {
      Get.snackbar(
        'Unavailable',
        'No shareable link is available for this video yet.',
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: const Color(0xFF1E293B),
        colorText: Colors.white,
      );
      return;
    }
    final link = LinkUpDeepLinkService.videoUri(
      videoId: videoId,
      baseUrl: dotenv.isInitialized ? dotenv.env['NETLIFY_URL'] : null,
    );
    final title = video.artistSongName?.trim() ?? '';
    final message = title.isNotEmpty
        ? 'Watch "$title" on LinkUp!\n$link'
        : 'Watch this video on LinkUp!\n$link';
    controller.logShare(videoId);
    SharePlus.instance.share(ShareParams(text: message));
  }

  Future<void> _downloadVideo(Video video) async {
    Get.snackbar(
      'Downloading video',
      'Saving this video for offline viewing…',
      snackPosition: SnackPosition.BOTTOM,
      backgroundColor: const Color(0xFF1E293B),
      colorText: Colors.white,
      showProgressIndicator: true,
      duration: const Duration(minutes: 2),
    );
    try {
      final downloaded = await VideoDownloadService.instance.download(video);
      Get.closeCurrentSnackbar();
      Get.snackbar(
        'Saved to Downloads',
        downloaded.title,
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: const Color(0xFF1E293B),
        colorText: Colors.white,
      );
    } catch (error) {
      Get.closeCurrentSnackbar();
      Get.snackbar(
        'Download failed',
        'Please check your connection and try again.',
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: const Color(0xFF1E293B),
        colorText: Colors.white,
      );
    }
  }

  /// e.g. "24 Dec 2026 · 2h ago" — the post date is always shown.
  String _formatVideoDate(DateTime? createdAt) {
    if (createdAt == null) return '';
    final local = createdAt.toLocal();
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final date = '${local.day} ${months[local.month - 1]} ${local.year}';
    final age = DateTime.now().difference(local);
    final String relative;
    if (age.inMinutes < 1) {
      relative = 'just now';
    } else if (age.inMinutes < 60) {
      relative = '${age.inMinutes}m ago';
    } else if (age.inHours < 24) {
      relative = '${age.inHours}h ago';
    } else if (age.inDays < 30) {
      relative = '${age.inDays}d ago';
    } else {
      return date;
    }
    return '$date · $relative';
  }

  String _formatCount(int value) {
    if (value >= 1000000) return '${(value / 1000000).toStringAsFixed(1)}M';
    if (value >= 1000) return '${(value / 1000).toStringAsFixed(1)}K';
    return '$value';
  }

  @override
  Widget build(BuildContext context) {
    final currentUserId = SupabaseAuth.currentUserId;
    final visible = ModalRoute.isCurrentOf(context) ?? true;

    return Scaffold(
      backgroundColor: Colors.black,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final isWide = constraints.maxWidth > 650;
          final topInset = MediaQuery.paddingOf(context).top;

          return Stack(
            fit: StackFit.expand,
            children: [
              // Feed body. Profile mode uses a fixed list with no
              // observable of its own, so anchor the Obx on isMuted
              // (mute toggling rebuilds the feed, which is harmless)
              // instead of letting GetX throw its improper-use error.
              Obx(() {
                controller.isMuted.value;
                final videos = _isProfile
                    ? _profileVideos
                    : _isFollowing
                    ? controller.followingVideos
                    : controller.forYouVideos;
                final isLoading =
                    !_isProfile &&
                    (_isFollowing
                        ? controller.isLoadingFollowing.value
                        : controller.isLoadingForYou.value);
                final error = _isProfile
                    ? null
                    : _isFollowing
                    ? controller.followingError.value
                    : controller.forYouError.value;

                if (isLoading && videos.isEmpty) {
                  return _buildLoadingState();
                }

                if (error != null && videos.isEmpty) {
                  return _buildErrorState(error);
                }

                if (videos.isEmpty) {
                  return _buildEmptyState();
                }

                if (_currentPage >= videos.length) {
                  _currentPage = 0;
                }

                final session = widget.mode == FeedMode.forYou
                    ? controller.forYouFeedSession.value
                    : 0;
                final pages = _pageController;
                final activeId = videos[_currentPage].id;
                if (visible && _watchVideoId != activeId) {
                  _startWatchLog(activeId);
                } else if (!visible) {
                  _flushWatchLog();
                }
                return RefreshIndicator(
                  onRefresh: () async {
                    if (!isLoading) await _refreshFeed();
                  },
                  edgeOffset: topInset + 64,
                  child: PageView.builder(
                    key: ValueKey(session),
                    physics: const AlwaysScrollableScrollPhysics(),
                    controller: pages,
                    scrollDirection: Axis.vertical,
                    itemCount: videos.length,
                    onPageChanged: (index) {
                      if (!visible ||
                          pages != _pageController ||
                          index >= videos.length ||
                          (widget.mode == FeedMode.forYou &&
                              session != controller.forYouFeedSession.value)) {
                        return;
                      }
                      _startWatchLog(
                        index < videos.length ? videos[index].id : null,
                      );
                      setState(() => _currentPage = index);
                      if (_isProfile) {
                        // Stay inside this creator's list only.
                      } else if (_isFollowing) {
                        controller.followingPageIndex.value = index;
                      } else {
                        // Also releases the shared-link pin once the
                        // viewer scrolls away from the linked video.
                        controller.onForYouPageChanged(index);
                      }
                    },
                    itemBuilder: (context, index) {
                      final video = videos[index];
                      return KeyedSubtree(
                        key: ValueKey(video.id ?? 'video_$index'),
                        child: _buildVideoItemPage(
                          video: video,
                          visible: visible,
                          index: index,
                          totalCount: videos.length,
                          currentUserId: currentUserId,
                          constraints: constraints,
                          isWide: isWide,
                          topInset: topInset,
                        ),
                      );
                    },
                  ),
                );
              }),

              // Top floating header bar
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: _buildTopHeader(topInset: topInset, isWide: isWide),
              ),
              if (!_isProfile)
                Positioned(
                  top: topInset + 70,
                  left: 0,
                  right: 0,
                  child: LiveStreamFeedTray(
                    followingOnly: _isFollowing,
                    onOpenStream: _openLiveStream,
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildTopHeader({required double topInset, required bool isWide}) {
    return Container(
      padding: EdgeInsets.fromLTRB(
        isWide ? 24 : 14,
        topInset + 10,
        isWide ? 24 : 14,
        18,
      ),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.black.withValues(alpha: 0.72),
            Colors.black.withValues(alpha: 0.28),
            Colors.transparent,
          ],
        ),
      ),
      child: Row(
        children: [
          if (_isProfile)
            _GlassIconButton(
              tooltip: 'Back to profile',
              icon: Icons.arrow_back_rounded,
              onTap: () => Get.back(),
            )
          else
            // LinkUp AI quick pill
            _GlassPillButton(
              onTap: _openAiChat,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.auto_awesome_rounded,
                    color: Color(0xFF60A5FA),
                    size: 16,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    "AI",
                    style: GoogleFonts.poppins(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),

          // Centered feed switcher pill
          Expanded(
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(24),
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                    child: Container(
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.42),
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.14),
                        ),
                      ),
                      child: _isProfile
                          ? Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 7,
                              ),
                              child: Text(
                                widget.profileTitle ?? 'Videos',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.poppins(
                                  color: Colors.white,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            )
                          : Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _FeedTabChip(
                                  label: "Following",
                                  selected: _isFollowing,
                                  onTap: _isFollowing
                                      ? null
                                      : widget.onSwitchToFollowing,
                                ),
                                _FeedTabChip(
                                  label: "For You",
                                  selected: !_isFollowing,
                                  onTap: !_isFollowing
                                      ? null
                                      : widget.onSwitchToForYou,
                                ),
                              ],
                            ),
                    ),
                  ),
                ),
              ),
            ),
          ),

          // Inbox bell, Mute & Refresh controls
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ValueListenableBuilder<int>(
                valueListenable: NotificationInboxService.unreadCount,
                builder: (context, unread, _) => _GlassIconButton(
                  tooltip: unread > 0
                      ? '$unread new notification${unread == 1 ? '' : 's'}'
                      : 'Notifications',
                  icon: Icons.notifications_rounded,
                  badgeCount: unread,
                  onTap: _openNotifications,
                ),
              ),
              const SizedBox(width: 8),
              Obx(
                () => _GlassIconButton(
                  tooltip: controller.isMuted.value ? 'Unmute' : 'Mute',
                  icon: controller.isMuted.value
                      ? Icons.volume_off_rounded
                      : Icons.volume_up_rounded,
                  onTap: controller.toggleMute,
                ),
              ),
              if (!_isProfile) const SizedBox(width: 8),
              if (!_isProfile)
                Obx(() {
                  final loading = _isFollowing
                      ? controller.isLoadingFollowing.value
                      : controller.isLoadingForYou.value;
                  // No auto refresh: new videos only appear after tapping
                  // this button. The badge says how many are waiting.
                  final pending = _isFollowing
                      ? 0
                      : controller.pendingNewVideoCount.value;
                  return _GlassIconButton(
                    tooltip: pending > 0
                        ? '$pending new video${pending == 1 ? '' : 's'} — tap to refresh'
                        : 'Refresh feed',
                    icon: Icons.refresh_rounded,
                    isSpinning: loading,
                    badgeCount: pending,
                    onTap: loading ? null : _refreshFeed,
                  );
                }),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildVideoItemPage({
    required bool visible,
    required Video video,
    required int index,
    required int totalCount,
    required String currentUserId,
    required BoxConstraints constraints,
    required bool isWide,
    required double topInset,
  }) {
    final isActive = visible && index == _currentPage;
    final videoId = video.id ?? '';
    final headerClearance = topInset + 72;
    const progressControllerClearance = 88.0;

    if (isWide) {
      // Wide/tablet theater mode: centered 9:16 video card with action rail outside.
      final cardHeight = (constraints.maxHeight - headerClearance - 24).clamp(
        320.0,
        820.0,
      );
      final cardWidth = (cardHeight * 9 / 16).clamp(280.0, 460.0);

      return Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF090D16), Color(0xFF0F172A), Color(0xFF090D16)],
          ),
        ),
        padding: EdgeInsets.only(top: headerClearance, bottom: 16),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            // Centered video frame
            Container(
              width: cardWidth,
              height: cardHeight,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF3B82F6).withValues(alpha: 0.16),
                    blurRadius: 36,
                    spreadRadius: 2,
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(24),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _buildPlayer(
                      video,
                      videoId,
                      isActive,
                      index: index,
                      totalCount: totalCount,
                    ),
                    _buildBottomScrim(),
                    Positioned(
                      left: 16,
                      right: 16,
                      bottom: progressControllerClearance,
                      child: _buildCaptionBlock(
                        video: video,
                        videoId: videoId,
                        currentUserId: currentUserId,
                        maxHeight: cardHeight * 0.36,
                      ),
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(width: 18),

            // Side action rail & page nav arrows
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (totalCount > 1) ...[
                  _GlassIconButton(
                    tooltip: 'Previous video',
                    icon: Icons.keyboard_arrow_up_rounded,
                    onTap: _currentPage > 0
                        ? () => _pageController.previousPage(
                            duration: const Duration(milliseconds: 300),
                            curve: Curves.easeOut,
                          )
                        : null,
                  ),
                  const SizedBox(height: 8),
                  _GlassIconButton(
                    tooltip: 'Next video',
                    icon: Icons.keyboard_arrow_down_rounded,
                    onTap: _currentPage < totalCount - 1
                        ? () => _pageController.nextPage(
                            duration: const Duration(milliseconds: 300),
                            curve: Curves.easeOut,
                          )
                        : null,
                  ),
                  const SizedBox(height: 20),
                ],
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: (cardHeight - 110).clamp(180.0, 520.0),
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.bottomCenter,
                    child: _buildActionRail(
                      video: video,
                      videoId: videoId,
                      currentUserId: currentUserId,
                      isCompactHeight: false,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }

    // Mobile full-bleed layout
    final isShort = constraints.maxHeight < 600;
    final availableActionHeight = (constraints.maxHeight - headerClearance - 28)
        .clamp(160.0, 600.0);

    return Stack(
      fit: StackFit.expand,
      children: [
        _buildPlayer(
          video,
          videoId,
          isActive,
          index: index,
          totalCount: totalCount,
        ),

        // Bottom readability scrim
        IgnorePointer(child: _buildBottomScrim()),

        // Right-side action rail (responsive scaling on short/split screens)
        Positioned(
          right: 10,
          bottom: progressControllerClearance + (isShort ? 14 : 22),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: availableActionHeight),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.bottomCenter,
              child: _buildActionRail(
                video: video,
                videoId: videoId,
                currentUserId: currentUserId,
                isCompactHeight: isShort,
              ),
            ),
          ),
        ),

        // Bottom-left creator & caption overlay
        Positioned(
          left: 14,
          right: 84,
          bottom: progressControllerClearance + (isShort ? 14 : 22),
          child: _buildCaptionBlock(
            video: video,
            videoId: videoId,
            currentUserId: currentUserId,
            maxHeight: constraints.maxHeight * 0.34,
          ),
        ),
      ],
    );
  }

  Widget _buildPlayer(
    Video video,
    String videoId,
    bool isActive, {
    required int index,
    required int totalCount,
  }) {
    return Obx(
      () => VideoPlayerItem(
        videoUrl: video.videoUrl ?? "",
        videoId: videoId,
        thumbnailUrl: video.thumbnailUrl,
        isActive: isActive,
        isMuted: controller.isMuted.value,
        isPausedExternally: controller.isExternallyPaused.value,
        showProgressBar: true,
        onVideoCompleted: index < totalCount - 1
            ? () => _advanceToNextVideo(index, totalCount, videoId)
            : null,
        onDoubleTapLike: videoId.isEmpty
            ? null
            : () {
                if (!controller.isLiked(videoId)) {
                  controller.toggleLike(videoId);
                }
              },
      ),
    );
  }

  void _advanceToNextVideo(int completedIndex, int totalCount, String videoId) {
    final videos = _isProfile
        ? _profileVideos
        : _isFollowing
        ? controller.followingVideos
        : controller.forYouVideos;
    if (!mounted ||
        ModalRoute.isCurrentOf(context) == false ||
        completedIndex >= videos.length ||
        videos[completedIndex].id != videoId ||
        !_pageController.hasClients ||
        _currentPage != completedIndex ||
        completedIndex >= totalCount - 1) {
      return;
    }

    unawaited(
      _pageController.nextPage(
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  Widget _buildBottomScrim() {
    return Align(
      alignment: Alignment.bottomCenter,
      child: Container(
        height: 260,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Colors.transparent,
              Colors.black.withValues(alpha: 0.45),
              Colors.black.withValues(alpha: 0.82),
            ],
            stops: const [0.0, 0.5, 1.0],
          ),
        ),
      ),
    );
  }

  Widget _buildActionRail({
    required Video video,
    required String videoId,
    required String currentUserId,
    required bool isCompactHeight,
  }) {
    final gap = isCompactHeight ? 12.0 : 18.0;
    final creatorId = video.userId ?? '';
    final canFollow = creatorId.isNotEmpty && creatorId != currentUserId;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (creatorId.isNotEmpty) ...[
          SizedBox(
            height: canFollow ? 60 : 50,
            width: 54,
            child: Stack(
              alignment: Alignment.topCenter,
              clipBehavior: Clip.none,
              children: [
                ProfileIcon(
                  userId: creatorId,
                  size: 48,
                  showBorder: true,
                  onTap: () => _openProfile(creatorId),
                ),
                if (canFollow)
                  Positioned(
                    bottom: 0,
                    child: FollowButton(
                      targetUserId: creatorId,
                      currentUserId: currentUserId,
                      compact: true,
                    ),
                  ),
              ],
            ),
          ),
          SizedBox(height: gap),
        ],

        // Like button + count
        Obx(() {
          final liveVideo =
              controller.findVideoById(
                videoId,
                isFollowingFeed: _isFollowing,
              ) ??
              video;
          final isLiked = videoId.isNotEmpty && controller.isLiked(videoId);
          final count = liveVideo.likesCount ?? 0;

          return _RailActionButton(
            icon: isLiked
                ? Icons.favorite_rounded
                : Icons.favorite_border_rounded,
            iconColor: isLiked ? const Color(0xFFFF3B5C) : Colors.white,
            label: _formatCount(count),
            isHighlighted: isLiked,
            onTap: videoId.isEmpty
                ? null
                : () => controller.toggleLike(videoId),
            onLabelTap: videoId.isEmpty
                ? null
                : () => showEngagementSheet(context, videoId: videoId),
          );
        }),

        SizedBox(height: gap),

        // Comment button + count
        Obx(() {
          final liveVideo =
              controller.findVideoById(
                videoId,
                isFollowingFeed: _isFollowing,
              ) ??
              video;
          final count = liveVideo.commentsCount ?? 0;

          return _RailActionButton(
            icon: Icons.chat_bubble_rounded,
            iconColor: Colors.white,
            label: _formatCount(count),
            onTap: videoId.isEmpty
                ? null
                : () => _openComments(liveVideo, currentUserId),
          );
        }),

        SizedBox(height: gap),

        // Views count
        Obx(() {
          final liveVideo =
              controller.findVideoById(
                videoId,
                isFollowingFeed: _isFollowing,
              ) ??
              video;
          final count = liveVideo.viewsCount ?? 0;

          return _RailActionButton(
            icon: Icons.visibility_rounded,
            iconColor: Colors.white,
            label: _formatCount(count),
            onTap: videoId.isEmpty
                ? null
                : () => showEngagementSheet(
                    context,
                    videoId: videoId,
                    initialTab: 1,
                  ),
          );
        }),

        SizedBox(height: gap),

        // Share button + count (tap count: who shared)
        Obx(() {
          final liveVideo =
              controller.findVideoById(
                videoId,
                isFollowingFeed: _isFollowing,
              ) ??
              video;
          final count = liveVideo.sharesCount ?? 0;
          return _RailActionButton(
            icon: Icons.reply_rounded,
            flipHorizontally: true,
            iconColor: Colors.white,
            label: count > 0 ? _formatCount(count) : 'Share',
            onTap: () => _shareVideo(liveVideo),
            onLabelTap: videoId.isEmpty
                ? null
                : () => showEngagementSheet(
                    context,
                    videoId: videoId,
                    initialTab: 2,
                  ),
          );
        }),
        SizedBox(height: gap),
        _RailActionButton(
          icon: Icons.download_for_offline_outlined,
          iconColor: Colors.white,
          label: 'Save',
          onTap: () => _downloadVideo(video),
        ),
      ],
    );
  }

  Widget _buildCaptionBlock({
    required Video video,
    required String videoId,
    required String currentUserId,
    required double maxHeight,
  }) {
    final creatorId = video.userId ?? '';
    final isExpanded = _expandedCaptions.contains(videoId);
    final title = video.artistSongName?.trim() ?? '';
    final audioTrackName = video.feedAudioTrackName ?? '';
    final description = video.cleanDescription;
    final canFollow = creatorId.isNotEmpty && creatorId != currentUserId;

    void toggleCaption() {
      if (videoId.isEmpty) return;
      setState(() {
        if (isExpanded) {
          _expandedCaptions.remove(videoId);
        } else {
          _expandedCaptions.add(videoId);
        }
      });
    }

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: isExpanded
            ? (maxHeight * 1.6).clamp(180.0, 420.0)
            : maxHeight.clamp(90.0, 260.0),
      ),
      child: SingleChildScrollView(
        physics: isExpanded
            ? const BouncingScrollPhysics()
            : const NeverScrollableScrollPhysics(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            // Creator handle + inline follow pill
            if (creatorId.isNotEmpty)
              Obx(() {
                final creator = controller.usersCache[creatorId];
                final displayName = (creator?.name?.isNotEmpty ?? false)
                    ? creator!.name!
                    : 'Creator';

                return Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: GestureDetector(
                        onTap: () => _openProfile(creatorId),
                        child: Text(
                          "@$displayName",
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.poppins(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            shadows: const [
                              Shadow(color: Colors.black54, blurRadius: 6),
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (canFollow) ...[
                      const SizedBox(width: 10),
                      FollowButton(
                        targetUserId: creatorId,
                        currentUserId: currentUserId,
                        width: 68,
                        height: 26,
                      ),
                    ],
                  ],
                );
              }),

            if (_formatVideoDate(video.createdAt).isNotEmpty) ...[
              const SizedBox(height: 3),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.calendar_today_rounded,
                    color: Colors.white.withValues(alpha: 0.75),
                    size: 12,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    _formatVideoDate(video.createdAt),
                    style: GoogleFonts.poppins(
                      color: Colors.white.withValues(alpha: 0.82),
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                      shadows: const [
                        Shadow(color: Colors.black54, blurRadius: 6),
                      ],
                    ),
                  ),
                ],
              ),
            ],

            if (title.isNotEmpty) ...[
              const SizedBox(height: 6),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: toggleCaption,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Padding(
                      padding: EdgeInsets.only(top: 1),
                      child: Icon(
                        Icons.movie_creation_outlined,
                        color: Color(0xFFB49BFF),
                        size: 16,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        title,
                        maxLines: isExpanded ? null : 1,
                        overflow: isExpanded
                            ? TextOverflow.visible
                            : TextOverflow.ellipsis,
                        style: GoogleFonts.poppins(
                          color: Colors.white.withValues(alpha: 0.95),
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          height: 1.35,
                          shadows: const [
                            Shadow(color: Colors.black54, blurRadius: 6),
                          ],
                        ),
                      ),
                    ),
                    if (title.length > 40 || description.length > 90)
                      Icon(
                        isExpanded
                            ? Icons.keyboard_arrow_up_rounded
                            : Icons.keyboard_arrow_down_rounded,
                        color: Colors.white.withValues(alpha: 0.85),
                        size: 18,
                      ),
                  ],
                ),
              ),
            ],

            // Facebook Reels-style audio label: black pill box with
            // a music note and the audio name, on the video itself.
            if (audioTrackName.isNotEmpty) ...[
              const SizedBox(height: 7),
              Align(
                alignment: Alignment.centerLeft,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: toggleCaption,
                  child: Container(
                    constraints: const BoxConstraints(maxWidth: 280),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.72),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.18),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.music_note_rounded,
                          color: Colors.white,
                          size: 15,
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            audioTrackName,
                            maxLines: isExpanded ? null : 1,
                            overflow: isExpanded
                                ? TextOverflow.visible
                                : TextOverflow.ellipsis,
                            style: GoogleFonts.poppins(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              height: 1.3,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],

            if (description.isNotEmpty) ...[
              const SizedBox(height: 5),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: toggleCaption,
                child: Text.rich(
                  _buildStyledCaptionSpan(description),
                  maxLines: isExpanded ? null : 2,
                  overflow: isExpanded
                      ? TextOverflow.visible
                      : TextOverflow.ellipsis,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  TextSpan _buildStyledCaptionSpan(String text) {
    final words = text.split(' ');
    final spans = <TextSpan>[];
    for (var i = 0; i < words.length; i++) {
      final word = words[i];
      final isTag = word.startsWith('#') && word.length > 1;
      spans.add(
        TextSpan(
          text: i == words.length - 1 ? word : '$word ',
          style: GoogleFonts.poppins(
            color: isTag
                ? const Color(0xFF60A5FA)
                : Colors.white.withValues(alpha: 0.88),
            fontSize: 13,
            fontWeight: isTag ? FontWeight.w600 : FontWeight.w400,
            height: 1.35,
            shadows: const [Shadow(color: Colors.black54, blurRadius: 6)],
          ),
        ),
      );
    }
    return TextSpan(children: spans);
  }

  Widget _buildLoadingState() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF0F172A), Color(0xFF020617)],
        ),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: const Color(0xFF3B82F6).withValues(alpha: 0.14),
                shape: BoxShape.circle,
                border: Border.all(
                  color: const Color(0xFF60A5FA).withValues(alpha: 0.25),
                ),
              ),
              child: const SizedBox(
                width: 34,
                height: 34,
                child: CircularProgressIndicator(
                  strokeWidth: 3,
                  color: Color(0xFF60A5FA),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              _isFollowing
                  ? "Loading following feed..."
                  : "Curating For You...",
              style: GoogleFonts.poppins(
                color: Colors.white70,
                fontSize: 14,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildErrorState(String message) {
    return _FeedPlaceholderState(
      icon: Icons.cloud_off_rounded,
      title: "Unable to load videos",
      subtitle: message,
      primaryLabel: "Try Again",
      primaryIcon: Icons.refresh_rounded,
      onPrimaryTap: _refreshFeed,
    );
  }

  Widget _buildEmptyState() {
    if (_isFollowing) {
      final notFollowingAnyone = controller.isFollowingListEmpty.value;
      return _FeedPlaceholderState(
        icon: notFollowingAnyone
            ? Icons.person_add_alt_1_rounded
            : Icons.video_library_outlined,
        title: notFollowingAnyone
            ? "Follow creators to fill this feed"
            : "No videos from followed creators yet",
        subtitle: notFollowingAnyone
            ? "Creators you follow in For You or Discover will appear right here."
            : "Check back soon or refresh to see their latest uploads.",
        primaryLabel: widget.onSwitchToForYou != null
            ? "Explore For You"
            : "Refresh",
        primaryIcon: widget.onSwitchToForYou != null
            ? Icons.explore_rounded
            : Icons.refresh_rounded,
        onPrimaryTap: widget.onSwitchToForYou ?? _refreshFeed,
        secondaryLabel: widget.onSwitchToDiscover != null
            ? "Discover Creators"
            : "Refresh",
        onSecondaryTap: widget.onSwitchToDiscover ?? _refreshFeed,
      );
    }

    return _FeedPlaceholderState(
      icon: Icons.videocam_rounded,
      title: "No videos yet",
      subtitle: "Be the first to share a video with the LinkUp community!",
      primaryLabel: widget.onSwitchToUpload != null
          ? "Upload Video"
          : "Refresh",
      primaryIcon: widget.onSwitchToUpload != null
          ? Icons.add_circle_outline_rounded
          : Icons.refresh_rounded,
      onPrimaryTap: widget.onSwitchToUpload ?? _refreshFeed,
      secondaryLabel: "Refresh",
      onSecondaryTap: _refreshFeed,
    );
  }
}

class _FeedTabChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback? onTap;

  const _FeedTabChip({required this.label, required this.selected, this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(
          gradient: selected
              ? const LinearGradient(
                  colors: [Color(0xFF3B82F6), Color(0xFF8B5CF6)],
                )
              : null,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(
          label,
          style: GoogleFonts.poppins(
            color: selected ? Colors.white : Colors.white70,
            fontSize: 13,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}

class _GlassPillButton extends StatelessWidget {
  final VoidCallback? onTap;
  final Widget child;

  const _GlassPillButton({required this.onTap, required this.child});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.42),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

class _GlassIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool isSpinning;
  final int badgeCount;

  const _GlassIconButton({
    required this.icon,
    required this.tooltip,
    this.onTap,
    this.isSpinning = false,
    this.badgeCount = 0,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: onTap,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                child: Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.42),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.15),
                    ),
                  ),
                  child: isSpinning
                      ? const Padding(
                          padding: EdgeInsets.all(10),
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : Icon(
                          icon,
                          color: onTap == null ? Colors.white30 : Colors.white,
                          size: 20,
                        ),
                ),
              ),
            ),
            if (badgeCount > 0)
              Positioned(
                right: -5,
                top: -5,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFF3B5C),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.black, width: 1.5),
                  ),
                  child: Text(
                    badgeCount > 99 ? '99+' : '$badgeCount',
                    style: GoogleFonts.poppins(
                      color: Colors.white,
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _RailActionButton extends StatefulWidget {
  final IconData icon;
  final Color iconColor;
  final String label;
  final VoidCallback? onTap;
  final VoidCallback? onLabelTap;
  final bool isHighlighted;
  final bool flipHorizontally;

  const _RailActionButton({
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.onTap,
    this.onLabelTap,
    this.isHighlighted = false,
    this.flipHorizontally = false,
  });

  @override
  State<_RailActionButton> createState() => _RailActionButtonState();
}

class _RailActionButtonState extends State<_RailActionButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _bounceCtrl;
  late final Animation<double> _scaleAnim;

  @override
  void initState() {
    super.initState();
    _bounceCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    );
    _scaleAnim = TweenSequence<double>([
      TweenSequenceItem(tween: Tween(begin: 1.0, end: 1.25), weight: 50),
      TweenSequenceItem(tween: Tween(begin: 1.25, end: 1.0), weight: 50),
    ]).animate(CurvedAnimation(parent: _bounceCtrl, curve: Curves.easeOut));
  }

  @override
  void dispose() {
    _bounceCtrl.dispose();
    super.dispose();
  }

  void _handleTap() {
    if (widget.onTap == null) return;
    _bounceCtrl.forward(from: 0.0);
    widget.onTap!();
  }

  @override
  Widget build(BuildContext context) {
    final iconWidget = Icon(
      widget.icon,
      color: widget.iconColor,
      size: 26,
      shadows: widget.isHighlighted
          ? [
              Shadow(
                color: widget.iconColor.withValues(alpha: 0.6),
                blurRadius: 12,
              ),
            ]
          : null,
    );

    return GestureDetector(
      onTap: widget.onTap == null ? null : _handleTap,
      behavior: HitTestBehavior.opaque,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ScaleTransition(
            scale: _scaleAnim,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(24),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                child: Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: widget.isHighlighted
                        ? widget.iconColor.withValues(alpha: 0.18)
                        : Colors.black.withValues(alpha: 0.36),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: widget.isHighlighted
                          ? widget.iconColor.withValues(alpha: 0.45)
                          : Colors.white.withValues(alpha: 0.14),
                    ),
                  ),
                  child: Center(
                    child: widget.flipHorizontally
                        ? Transform.flip(flipX: true, child: iconWidget)
                        : iconWidget,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 4),
          GestureDetector(
            onTap: widget.onLabelTap,
            behavior: HitTestBehavior.opaque,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              child: Text(
                widget.label,
                style: GoogleFonts.poppins(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  shadows: const [Shadow(color: Colors.black54, blurRadius: 6)],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FeedPlaceholderState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final String primaryLabel;
  final IconData primaryIcon;
  final VoidCallback onPrimaryTap;
  final String? secondaryLabel;
  final VoidCallback? onSecondaryTap;

  const _FeedPlaceholderState({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.primaryLabel,
    required this.primaryIcon,
    required this.onPrimaryTap,
    this.secondaryLabel,
    this.onSecondaryTap,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF0F172A), Color(0xFF1E1B4B), Color(0xFF090D16)],
        ),
      ),
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 80),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Container(
              padding: const EdgeInsets.all(26),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(26),
                border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 68,
                    height: 68,
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [Color(0xFF3B82F6), Color(0xFF8B5CF6)],
                      ),
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: const Color(
                            0xFF3B82F6,
                          ).withValues(alpha: 0.35),
                          blurRadius: 20,
                        ),
                      ],
                    ),
                    child: Icon(icon, color: Colors.white, size: 32),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: GoogleFonts.poppins(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    subtitle,
                    textAlign: TextAlign.center,
                    style: GoogleFonts.poppins(
                      color: Colors.white70,
                      fontSize: 13.5,
                      height: 1.45,
                    ),
                  ),
                  const SizedBox(height: 22),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: onPrimaryTap,
                      icon: Icon(primaryIcon, size: 19),
                      label: Text(
                        primaryLabel,
                        style: GoogleFonts.poppins(fontWeight: FontWeight.w600),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF3B82F6),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                  ),
                  if (secondaryLabel != null && onSecondaryTap != null) ...[
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton(
                        onPressed: onSecondaryTap,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white70,
                          side: BorderSide(
                            color: Colors.white.withValues(alpha: 0.18),
                          ),
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        child: Text(
                          secondaryLabel!,
                          style: GoogleFonts.poppins(
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
