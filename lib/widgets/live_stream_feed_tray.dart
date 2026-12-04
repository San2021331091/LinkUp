import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:vibely/authentication/supabase_auth.dart';

class LiveStreamFeedTray extends StatefulWidget {
  const LiveStreamFeedTray({
    super.key,
    required this.followingOnly,
    required this.onOpenStream,
  });

  final bool followingOnly;
  final ValueChanged<Map<String, dynamic>> onOpenStream;

  @override
  State<LiveStreamFeedTray> createState() => _LiveStreamFeedTrayState();
}

class _LiveStreamFeedTrayState extends State<LiveStreamFeedTray> {
  Timer? _refreshTimer;
  List<Map<String, dynamic>> _streams = const [];
  bool _loading = true;
  bool _fetching = false;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
    _refreshTimer = Timer.periodic(
      const Duration(seconds: 20),
      (_) => unawaited(_refresh()),
    );
  }

  @override
  void didUpdateWidget(covariant LiveStreamFeedTray oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.followingOnly != widget.followingOnly) {
      unawaited(_refresh());
    }
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_fetching) return;
    final client = SupabaseAuth.maybeClient;
    final currentUserId = SupabaseAuth.currentUserId;
    if (client == null || currentUserId.isEmpty) return;

    _fetching = true;
    try {
      List<String>? followedIds;
      if (widget.followingOnly) {
        final user = await client
            .from('users')
            .select('following')
            .eq('uid', currentUserId)
            .maybeSingle();
        followedIds = List<String>.from(user?['following'] ?? const []);
        if (followedIds.isEmpty) {
          if (mounted) setState(() => _streams = const []);
          return;
        }
      }

      final rows = widget.followingOnly
          ? await client
                .from('live_streams')
                .select('id, title, creator_id, created_at, join_code')
                .eq('status', 'live')
                .neq('creator_id', currentUserId)
                .inFilter('creator_id', followedIds!)
                .order('created_at', ascending: false)
                .limit(30)
          : await client
                .from('live_streams')
                .select('id, title, creator_id, created_at, join_code')
                .eq('status', 'live')
                .neq('creator_id', currentUserId)
                .order('created_at', ascending: false)
                .limit(30);
      final streams = rows
          .map((row) => Map<String, dynamic>.from(row as Map))
          .toList(growable: false);

      final creatorIds = streams
          .map((stream) => stream['creator_id']?.toString() ?? '')
          .where((id) => id.isNotEmpty)
          .toSet()
          .toList(growable: false);
      final profiles = creatorIds.isEmpty
          ? const <dynamic>[]
          : await client
                .from('users')
                .select('uid, name, image')
                .inFilter('uid', creatorIds);
      final profilesById = <String, Map<String, dynamic>>{
        for (final profile in profiles)
          (profile['uid']?.toString() ?? ''):
              Map<String, dynamic>.from(profile as Map),
      };
      final enriched = streams.map((stream) {
        final profile = profilesById[stream['creator_id']?.toString() ?? ''];
        return <String, dynamic>{
          ...stream,
          'creator_name': profile?['name']?.toString() ?? 'Creator',
          'creator_image': profile?['image']?.toString() ?? '',
        };
      }).toList(growable: false);

      if (mounted) {
        setState(() {
          _streams = enriched;
          _loading = false;
        });
      }
    } catch (error) {
      debugPrint('Live feed refresh failed: $error');
      if (mounted) setState(() => _loading = false);
    } finally {
      _fetching = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading || _streams.isEmpty) return const SizedBox.shrink();

    return Container(
      height: 92,
      margin: const EdgeInsets.symmetric(horizontal: 12),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 7),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.48),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: const BoxDecoration(
                  color: Color(0xFFFF3E67),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                'LIVE NOW',
                style: GoogleFonts.poppins(
                  color: Colors.white,
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.8,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _streams.length,
              separatorBuilder: (_, _) => const SizedBox(width: 12),
              itemBuilder: (context, index) {
                final stream = _streams[index];
                final imageUrl = stream['creator_image']?.toString() ?? '';
                final creatorName = stream['creator_name']?.toString() ?? 'Creator';
                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => widget.onOpenStream(stream),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 42,
                        height: 42,
                        child: Stack(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(2),
                              decoration: const BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: LinearGradient(
                                  colors: [
                                    Color(0xFFFF3E67),
                                    Color(0xFFFF9C54),
                                  ],
                                ),
                              ),
                              child: CircleAvatar(
                                backgroundColor: const Color(0xFF1E293B),
                                backgroundImage: imageUrl.isEmpty
                                    ? null
                                    : NetworkImage(imageUrl),
                                child: imageUrl.isEmpty
                                    ? const Icon(
                                        Icons.person_rounded,
                                        color: Colors.white70,
                                        size: 20,
                                      )
                                    : null,
                              ),
                            ),
                            Positioned(
                              right: 0,
                              bottom: 0,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFFF3E67),
                                  borderRadius: BorderRadius.circular(5),
                                  border: Border.all(
                                    color: Colors.black,
                                    width: 1,
                                  ),
                                ),
                                child: Text(
                                  'LIVE',
                                  style: GoogleFonts.poppins(
                                    color: Colors.white,
                                    fontSize: 6,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 7),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 112),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              creatorName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.poppins(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              stream['title']?.toString() ?? 'Live stream',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.poppins(
                                color: Colors.white70,
                                fontSize: 9,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
