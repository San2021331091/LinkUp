import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/controller/video_feed_controller.dart';
import 'package:vibely/services/notification_inbox_service.dart';

class FollowButton extends StatefulWidget {
  final String targetUserId;
  final String currentUserId;
  final double width;
  final double height;
  final bool compact;
  final bool showFollowerCount;

  const FollowButton({
    super.key,
    required this.targetUserId,
    required this.currentUserId,
    this.width = 86,
    this.height = 32,
    this.compact = false,
    this.showFollowerCount = false,
  });

  @override
  State<FollowButton> createState() => _FollowButtonState();
}

class _FollowButtonState extends State<FollowButton> {
  bool _fallbackIsFollowing = false;
  int _fallbackFollowersCount = 0;
  bool _fallbackLoading = false;

  bool get _useFeedController => Get.isRegistered<VideoFeedController>();

  @override
  void initState() {
    super.initState();
    if (!_useFeedController) {
      _loadFallbackFollowStatus();
    }
  }

  @override
  void didUpdateWidget(covariant FollowButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_useFeedController && oldWidget.targetUserId != widget.targetUserId) {
      _loadFallbackFollowStatus();
    }
  }

  Future<void> _loadFallbackFollowStatus() async {
    final client = SupabaseAuth.maybeClient;
    if (client == null ||
        widget.currentUserId.isEmpty ||
        widget.targetUserId.isEmpty) {
      return;
    }

    try {
      final currentUser = await client
          .from('users')
          .select('following')
          .eq('uid', widget.currentUserId)
          .maybeSingle();

      final targetUser = await client
          .from('users')
          .select('followers_count')
          .eq('uid', widget.targetUserId)
          .maybeSingle();

      if (!mounted) return;
      if (currentUser != null && targetUser != null) {
        final followingList = List<dynamic>.from(
          currentUser['following'] ?? [],
        );
        setState(() {
          _fallbackIsFollowing = followingList.contains(widget.targetUserId);
          _fallbackFollowersCount =
              (targetUser['followers_count'] as int?) ?? 0;
        });
      }
    } catch (e) {
      debugPrint("Error loading follow status: $e");
    }
  }

  Future<void> _toggleFallbackFollow() async {
    final client = SupabaseAuth.maybeClient;
    if (client == null ||
        _fallbackLoading ||
        widget.currentUserId.isEmpty ||
        widget.targetUserId.isEmpty) {
      return;
    }

    setState(() => _fallbackLoading = true);
    try {
      final usersTable = client.from('users');
      final currentUser = await usersTable
          .select('following')
          .eq('uid', widget.currentUserId)
          .maybeSingle();
      final targetUser = await usersTable
          .select('followers_count')
          .eq('uid', widget.targetUserId)
          .maybeSingle();

      if (currentUser == null || targetUser == null) return;

      final following = List<dynamic>.from(currentUser['following'] ?? []);
      int updatedFollowersCount = (targetUser['followers_count'] as int?) ?? 0;

      final nextFollowing = !_fallbackIsFollowing;
      if (nextFollowing) {
        if (!following.contains(widget.targetUserId)) {
          following.add(widget.targetUserId);
        }
        updatedFollowersCount += 1;
      } else {
        following.remove(widget.targetUserId);
        if (updatedFollowersCount > 0) updatedFollowersCount -= 1;
      }

      await usersTable
          .update({'following': following})
          .eq('uid', widget.currentUserId);
      await usersTable
          .update({'followers_count': updatedFollowersCount})
          .eq('uid', widget.targetUserId);

      // Inbox: tell them they gained a follower (or undo it).
      if (nextFollowing) {
        await NotificationInboxService.notify(
          recipientId: widget.targetUserId,
          type: 'follow',
        );
      } else {
        await NotificationInboxService.remove(
          recipientId: widget.targetUserId,
          type: 'follow',
        );
      }

      if (!mounted) return;
      setState(() {
        _fallbackIsFollowing = nextFollowing;
        _fallbackFollowersCount = updatedFollowersCount;
      });
    } catch (e) {
      debugPrint("Error toggling follow: $e");
    } finally {
      if (mounted) setState(() => _fallbackLoading = false);
    }
  }

  String _formatCount(int v) {
    if (v >= 1000000) return '${(v / 1000000).toStringAsFixed(1)}M';
    if (v >= 1000) return '${(v / 1000).toStringAsFixed(1)}K';
    return '$v';
  }

  Widget _buildButton({
    required bool isFollowing,
    required bool isBusy,
    required int followersCount,
    required VoidCallback onTap,
  }) {
    if (widget.compact) {
      return GestureDetector(
        onTap: isBusy ? null : onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
          width: 24,
          height: 24,
          decoration: BoxDecoration(
            gradient: isFollowing
                ? null
                : const LinearGradient(
                    colors: [Color(0xFF3B82F6), Color(0xFFEC4899)],
                  ),
            color: isFollowing ? const Color(0xFF1E293B) : null,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 1.5),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.35),
                blurRadius: 6,
              ),
            ],
          ),
          child: Center(
            child: isBusy
                ? const SizedBox(
                    width: 11,
                    height: 11,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.6,
                      color: Colors.white,
                    ),
                  )
                : Icon(
                    isFollowing ? Icons.check_rounded : Icons.add_rounded,
                    color: isFollowing ? const Color(0xFF60A5FA) : Colors.white,
                    size: 15,
                  ),
          ),
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        GestureDetector(
          onTap: isBusy ? null : onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            constraints: BoxConstraints(minWidth: widget.width),
            height: widget.height,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              gradient: isFollowing
                  ? null
                  : const LinearGradient(
                      colors: [Color(0xFF3B82F6), Color(0xFF8B5CF6)],
                    ),
              color: isFollowing ? Colors.white.withValues(alpha: 0.14) : null,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: isFollowing
                    ? Colors.white.withValues(alpha: 0.25)
                    : Colors.transparent,
              ),
            ),
            alignment: Alignment.center,
            child: isBusy
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : Text(
                    isFollowing ? 'Following' : 'Follow',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
          ),
        ),
        if (widget.showFollowerCount) ...[
          const SizedBox(height: 4),
          Text(
            '${_formatCount(followersCount)} followers',
            style: const TextStyle(
              color: Colors.white70,
              fontSize: 11,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_useFeedController) {
      final feedCtrl = Get.find<VideoFeedController>();
      return Obx(() {
        final isFollowing = feedCtrl.isFollowingUser(widget.targetUserId);
        final isBusy = feedCtrl.followPendingUsers.contains(
          widget.targetUserId,
        );
        final followersCount =
            feedCtrl.followerCountsCache[widget.targetUserId] ?? 0;

        return _buildButton(
          isFollowing: isFollowing,
          isBusy: isBusy,
          followersCount: followersCount,
          onTap: () => feedCtrl.toggleFollow(widget.targetUserId),
        );
      });
    }

    return _buildButton(
      isFollowing: _fallbackIsFollowing,
      isBusy: _fallbackLoading,
      followersCount: _fallbackFollowersCount,
      onTap: _toggleFallbackFollow,
    );
  }
}
