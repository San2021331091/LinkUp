import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/controller/video_feed_controller.dart';
import 'package:vibely/models/video.dart';
import 'package:vibely/screens/live_stream_screen.dart';
import 'package:vibely/screens/profile_screen.dart';
import 'package:vibely/screens/status_screen.dart';
import 'package:vibely/services/notification_inbox_service.dart';
import 'package:vibely/widgets/follow_button.dart';

class _InboxItem {
  final String id;
  final String actorId;
  final String type; // like | comment | follow | status | status_like | live
  final String? videoId;
  final String? statusId;
  final String? liveId;
  final String? commentText;
  final bool wasUnread;
  final DateTime? createdAt;
  String actorName = 'LinkUp user';
  String? actorImage;
  String? videoThumbnail;
  String? videoTitle;
  String? detailText;
  String? detailImage;

  _InboxItem({
    required this.id,
    required this.actorId,
    required this.type,
    required this.videoId,
    required this.statusId,
    required this.liveId,
    required this.commentText,
    required this.wasUnread,
    required this.createdAt,
  });
}

/// Inbox for everything: status posts, live starts, likes,
/// comments and follows. Tapping opens the exact status, live,
/// video or profile the notification is about.
class NotificationsScreen extends StatefulWidget {
  /// Lets the feed switch back to For You when a video is opened
  /// from the inbox (e.g. inbox opened from Following).
  final VoidCallback? onOpenVideoInForYou;

  const NotificationsScreen({super.key, this.onOpenVideoInForYou});

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  List<_InboxItem> _items = [];
  bool _loading = true;
  String? _error;
  String _filter = 'all';

  static const _filters = <(String, String)>[
    ('all', 'All'),
    ('status', 'Status'),
    ('live', 'Live'),
    ('like', 'Likes'),
    ('comment', 'Comments'),
    ('follow', 'Followers'),
  ];

  @override
  void initState() {
    super.initState();
    NotificationInboxService.startListening();
    unawaited(_load());
  }

  Future<void> _load() async {
    final client = SupabaseAuth.maybeClient;
    final uid = SupabaseAuth.currentUserId;
    if (client == null || uid.isEmpty) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'Sign in to see your notifications.';
        });
      }
      return;
    }
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final rows = await client
          .from('notifications')
          .select()
          .eq('user_id', uid)
          .order('created_at', ascending: false)
          .limit(100);
      final items = <_InboxItem>[];
      for (final row in rows as List) {
        final map = Map<String, dynamic>.from(row as Map);
        items.add(
          _InboxItem(
            id: map['id']?.toString() ?? '',
            actorId: map['actor_id']?.toString() ?? '',
            type: map['type']?.toString() ?? '',
            videoId: map['video_id']?.toString(),
            statusId: map['status_id']?.toString(),
            liveId: map['live_id']?.toString(),
            commentText: map['comment_text']?.toString(),
            wasUnread: map['is_read'] != true,
            createdAt: map['created_at'] == null
                ? null
                : DateTime.tryParse(map['created_at'].toString()),
          ),
        );
      }

      // Actor names/avatars in one query.
      final actorIds = items.map((e) => e.actorId).toSet().toList();
      if (actorIds.isNotEmpty) {
        final users = await client
            .from('users')
            .select('uid, name, image')
            .inFilter('uid', actorIds);
        final byId = <String, Map<String, dynamic>>{};
        for (final row in users as List) {
          final map = Map<String, dynamic>.from(row as Map);
          byId[map['uid']?.toString() ?? ''] = map;
        }
        for (final item in items) {
          final user = byId[item.actorId];
          final name = user?['name']?.toString().trim() ?? '';
          if (name.isNotEmpty) item.actorName = name;
          item.actorImage = user?['image']?.toString();
        }
      }

      // Video thumbnails/titles in one query.
      final videoIds = items
          .map((e) => e.videoId)
          .whereType<String>()
          .where((id) => id.isNotEmpty)
          .toSet()
          .toList();
      if (videoIds.isNotEmpty) {
        final videos = await client
            .from('videos')
            .select('id, thumbnail_url, artist_song_name')
            .inFilter('id', videoIds);
        final byId = <String, Map<String, dynamic>>{};
        for (final row in videos as List) {
          final map = Map<String, dynamic>.from(row as Map);
          byId[map['id']?.toString() ?? ''] = map;
        }
        for (final item in items) {
          final video = byId[item.videoId];
          item.videoThumbnail = video?['thumbnail_url']?.toString();
          item.videoTitle = video?['artist_song_name']?.toString();
        }
      }

      // Status text/image and live titles in one query each.
      final statusIds = items
          .map((e) => e.statusId)
          .whereType<String>()
          .where((id) => id.isNotEmpty)
          .toSet()
          .toList();
      if (statusIds.isNotEmpty) {
        try {
          final statuses = await client
              .from('statuses')
              .select('id, content, image_url')
              .inFilter('id', statusIds);
          final byId = <String, Map<String, dynamic>>{};
          for (final row in statuses as List) {
            final map = Map<String, dynamic>.from(row as Map);
            byId[map['id']?.toString() ?? ''] = map;
          }
          for (final item in items) {
            final status = byId[item.statusId];
            item.detailText = status?['content']?.toString();
            item.detailImage = status?['image_url']?.toString();
          }
        } catch (_) {}
      }
      final liveIds = items
          .map((e) => e.liveId)
          .whereType<String>()
          .where((id) => id.isNotEmpty)
          .toSet()
          .toList();
      if (liveIds.isNotEmpty) {
        try {
          final streams = await client
              .from('live_streams')
              .select('id, title, status')
              .inFilter('id', liveIds);
          final byId = <String, Map<String, dynamic>>{};
          for (final row in streams as List) {
            final map = Map<String, dynamic>.from(row as Map);
            byId[map['id']?.toString() ?? ''] = map;
          }
          for (final item in items) {
            final stream = byId[item.liveId];
            if (stream != null) {
              item.detailText = stream['status'] == 'live'
                  ? stream['title']?.toString()
                  : 'Live ended';
            }
          }
        } catch (_) {}
      }

      if (!mounted) return;
      setState(() {
        _items = items;
        _loading = false;
      });
      // Opening the inbox clears the badge, like TikTok. The dots
      // on this visit still show what was new.
      unawaited(NotificationInboxService.markAllRead());
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error =
            'Could not load notifications. If this is the first run, '
            'run supabase/notifications.sql once in the Supabase SQL '
            'editor, then pull to retry. ($e)';
      });
    }
  }

  List<_InboxItem> get _visible => _filter == 'all'
      ? _items
      : _items
            .where(
              (e) =>
                  e.type == _filter ||
                  (_filter == 'like' && e.type == 'status_like') ||
                  (_filter == 'status' && e.type == 'status_like'),
            )
            .toList();

  String _timeAgo(DateTime? time) {
    if (time == null) return '';
    final age = DateTime.now().difference(time.toLocal());
    if (age.inMinutes < 1) return 'just now';
    if (age.inMinutes < 60) return '${age.inMinutes}m';
    if (age.inHours < 24) return '${age.inHours}h';
    if (age.inDays < 7) return '${age.inDays}d';
    final local = time.toLocal();
    return '${local.day}/${local.month}/${local.year}';
  }

  Future<void> _openItem(_InboxItem item) async {
    if (item.type == 'status' || item.type == 'status_like') {
      await Get.to(() => StatusScreen(highlightStatusId: item.statusId));
      return;
    }
    if (item.type == 'live') {
      final client = SupabaseAuth.maybeClient;
      final liveId = item.liveId ?? '';
      if (client == null || liveId.isEmpty) return;
      try {
        final row = await client
            .from('live_streams')
            .select()
            .eq('id', liveId)
            .maybeSingle();
        if (row == null || row['status'] != 'live') {
          Get.snackbar(
            'Live ended',
            'This live stream has ended.',
            snackPosition: SnackPosition.BOTTOM,
            backgroundColor: const Color(0xFF1E293B),
            colorText: Colors.white,
          );
          return;
        }
        await Get.to(
          () => LiveStreamViewerScreen(stream: Map<String, dynamic>.from(row)),
        );
      } catch (e) {
        debugPrint('Open notification live failed: $e');
      }
      return;
    }
    if (item.type == 'follow') {
      if (item.actorId.isNotEmpty) {
        await Get.to(() => ProfileScreen(userId: item.actorId));
      }
      return;
    }
    final videoId = item.videoId ?? '';
    final client = SupabaseAuth.maybeClient;
    if (videoId.isEmpty || client == null) return;
    try {
      final row = await client
          .from('videos')
          .select()
          .eq('id', videoId)
          .maybeSingle();
      if (row == null) {
        Get.snackbar(
          'Video unavailable',
          'This video may have been deleted.',
          snackPosition: SnackPosition.BOTTOM,
          backgroundColor: const Color(0xFF1E293B),
          colorText: Colors.white,
        );
        return;
      }
      final video = Video.fromJson(Map<String, dynamic>.from(row));
      if (Get.isRegistered<VideoFeedController>()) {
        Get.find<VideoFeedController>().openVideoInForYou(video);
      }
      widget.onOpenVideoInForYou?.call();
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      debugPrint('Open notification video failed: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visible;
    return Scaffold(
      backgroundColor: const Color(0xFF0B1120),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0B1120),
        foregroundColor: Colors.white,
        elevation: 0,
        title: Text(
          'Inbox',
          style: GoogleFonts.poppins(fontWeight: FontWeight.w700),
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: Column(
            children: [
              SizedBox(
                height: 48,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  itemCount: _filters.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 8),
                  itemBuilder: (context, index) {
                    final (value, label) = _filters[index];
                    final selected = _filter == value;
                    return ChoiceChip(
                      label: Text(label),
                      selected: selected,
                      showCheckmark: false,
                      onSelected: (_) => setState(() => _filter = value),
                      labelStyle: GoogleFonts.poppins(
                        color: selected ? Colors.white : Colors.white70,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                      selectedColor: const Color(0xFF3B82F6),
                      backgroundColor: Colors.white.withValues(alpha: 0.08),
                      side: BorderSide.none,
                    );
                  },
                ),
              ),
              Expanded(child: _buildBody(visible)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody(List<_InboxItem> visible) {
    if (_loading && _items.isEmpty) {
      return const Center(
        child: CircularProgressIndicator(color: Color(0xFF60A5FA)),
      );
    }
    if (_error != null && _items.isEmpty) {
      return _messageState(
        icon: Icons.cloud_off_rounded,
        title: 'Notifications unavailable',
        subtitle: _error!,
        onRetry: _load,
      );
    }
    if (visible.isEmpty) {
      return _messageState(
        icon: Icons.notifications_none_rounded,
        title: 'No notifications yet',
        subtitle:
            'Status posts, live starts, likes, comments and new '
            'followers will show up here.',
        onRetry: _load,
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      color: const Color(0xFF60A5FA),
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
        itemCount: visible.length,
        separatorBuilder: (_, _) => const SizedBox(height: 6),
        itemBuilder: (context, index) => _buildTile(visible[index]),
      ),
    );
  }

  Widget _messageState({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onRetry,
  }) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: Colors.white38, size: 56),
            const SizedBox(height: 14),
            Text(
              title,
              textAlign: TextAlign.center,
              style: GoogleFonts.poppins(
                color: Colors.white,
                fontSize: 17,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: GoogleFonts.poppins(
                color: Colors.white60,
                fontSize: 13,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 18),
            OutlinedButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Retry'),
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.white,
                side: BorderSide(color: Colors.white.withValues(alpha: 0.25)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTile(_InboxItem item) {
    final (icon, iconColor, actionText) = switch (item.type) {
      'like' => (
        Icons.favorite_rounded,
        const Color(0xFFFF3B5C),
        'liked your video',
      ),
      'comment' => (
        Icons.mode_comment_rounded,
        const Color(0xFF60A5FA),
        'commented on your video',
      ),
      'follow' => (
        Icons.person_add_rounded,
        const Color(0xFF8B5CF6),
        'started following you',
      ),
      'status' => (
        Icons.forum_rounded,
        const Color(0xFF10B981),
        'posted a status',
      ),
      'status_like' => (
        Icons.favorite_rounded,
        const Color(0xFFFF3B5C),
        'liked your status',
      ),
      'live' => (Icons.live_tv_rounded, const Color(0xFFE53935), 'is live now'),
      _ => (
        Icons.notifications_rounded,
        Colors.white70,
        'sent you a notification',
      ),
    };
    final detail = item.type == 'comment'
        ? (item.commentText?.trim() ?? '')
        : ((item.detailText?.trim().isNotEmpty ?? false)
              ? item.detailText!.trim()
              : (item.videoTitle?.trim() ?? ''));
    return Material(
      color: item.wasUnread
          ? const Color(0xFF3B82F6).withValues(alpha: 0.13)
          : Colors.white.withValues(alpha: 0.04),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => _openItem(item),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  ClipOval(child: _actorAvatar(item)),
                  Positioned(
                    right: -3,
                    bottom: -3,
                    child: Container(
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(
                        color: iconColor,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: const Color(0xFF0B1120),
                          width: 2,
                        ),
                      ),
                      child: Icon(icon, color: Colors.white, size: 11),
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    RichText(
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      text: TextSpan(
                        style: GoogleFonts.poppins(
                          color: Colors.white70,
                          fontSize: 13.5,
                          height: 1.35,
                        ),
                        children: [
                          TextSpan(
                            text: item.actorName,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          TextSpan(text: ' $actionText'),
                          if (_timeAgo(item.createdAt).isNotEmpty)
                            TextSpan(
                              text: '  ·  ${_timeAgo(item.createdAt)}',
                              style: const TextStyle(color: Colors.white38),
                            ),
                        ],
                      ),
                    ),
                    if (detail.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        item.type == 'comment' ? '"$detail"' : detail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.poppins(
                          color: Colors.white54,
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
              if (item.type == 'follow')
                FollowButton(
                  targetUserId: item.actorId,
                  currentUserId: SupabaseAuth.currentUserId,
                  width: 78,
                )
              else
                _videoThumb(item),
              if (item.wasUnread) ...[
                const SizedBox(width: 8),
                Container(
                  width: 8,
                  height: 8,
                  decoration: const BoxDecoration(
                    color: Color(0xFF3B82F6),
                    shape: BoxShape.circle,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _actorAvatar(_InboxItem item) {
    final image = item.actorImage?.trim() ?? '';
    if (image.startsWith('http')) {
      return Image.network(
        image,
        width: 48,
        height: 48,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => Image.asset(
          'assets/default_avatar.png',
          width: 48,
          height: 48,
          fit: BoxFit.cover,
        ),
      );
    }
    return Image.asset(
      'assets/default_avatar.png',
      width: 48,
      height: 48,
      fit: BoxFit.cover,
    );
  }

  Widget _videoThumb(_InboxItem item) {
    if (item.type == 'live') {
      return Container(
        width: 42,
        height: 56,
        decoration: BoxDecoration(
          color: const Color(0xFFE53935),
          borderRadius: BorderRadius.circular(8),
        ),
        child: const Icon(Icons.live_tv_rounded, color: Colors.white),
      );
    }
    final thumb = (item.detailImage?.trim().isNotEmpty ?? false)
        ? item.detailImage!.trim()
        : (item.videoThumbnail?.trim() ?? '');
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: thumb.startsWith('http')
          ? Image.network(
              thumb,
              width: 42,
              height: 56,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => _thumbPlaceholder(),
            )
          : _thumbPlaceholder(),
    );
  }

  Widget _thumbPlaceholder() => Container(
    width: 42,
    height: 56,
    color: Colors.white.withValues(alpha: 0.08),
    child: const Icon(Icons.play_arrow_rounded, color: Colors.white54),
  );
}
