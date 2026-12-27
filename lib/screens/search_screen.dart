import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/controller/search_controller.dart';
import 'package:vibely/controller/video_feed_controller.dart';
import 'package:vibely/models/video.dart';
import 'package:vibely/screens/for_you_video_screen.dart';
import 'package:vibely/screens/live_stream_screen.dart';
import 'package:vibely/screens/live_tv_screen.dart';
import 'package:vibely/screens/profile_screen.dart';
import 'package:vibely/services/recommendation_service.dart';
import 'package:vibely/services/recommendation_weights_service.dart';
import 'package:vibely/widgets/profile_icon.dart';
import 'package:vibely/widgets/unity_banner_widget.dart';

/// Explore (TikTok-style Discover): search creators, browse trending
/// videos and hashtags, and jump into live streams. Tapping any video
/// opens it directly in the For You screen, like a profile tap.
class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final SearchControllerX controller = Get.put(SearchControllerX());
  final TextEditingController searchController = TextEditingController();
  List<Video> _trending = const [];
  List<Map<String, dynamic>> _liveStreams = const [];
  String? _selectedHashtag;
  bool _loadingExplore = true;
  String? _exploreError;

  @override
  void initState() {
    super.initState();
    unawaited(_loadExplore());
  }

  @override
  void dispose() {
    searchController.dispose();
    super.dispose();
  }

  Future<void> _loadExplore() async {
    final client = SupabaseAuth.maybeClient;
    if (client == null) {
      setState(() {
        _loadingExplore = false;
        _exploreError = 'Sign in to explore LinkUp.';
      });
      return;
    }
    try {
      final results = await Future.wait<dynamic>([
        client
            .from('videos')
            .select()
            .order('views_count', ascending: false)
            .limit(60),
        client
            .from('live_streams')
            .select('id, title, creator_id, created_at, status')
            .eq('status', 'live')
            .order('created_at', ascending: false)
            .limit(20),
        RecommendationWeightsService.load(),
      ]);
      final videos = (results[0] as List)
          .map((row) => Video.fromJson(Map<String, dynamic>.from(row as Map)))
          .toList();
      // Same recommendation scoring as For You, so Explore surfaces
      // fresh, engaging videos instead of only all-time view counts.
      final weights = results[2] as RecommendationWeights;
      final ranked = RecommendationService(weights: weights).rank(videos);
      if (!mounted) return;
      setState(() {
        _trending = ranked;
        _liveStreams = (results[1] as List)
            .map((row) => Map<String, dynamic>.from(row as Map))
            .toList();
        _loadingExplore = false;
        _exploreError = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadingExplore = false;
        _exploreError = 'Could not load Explore. Tap refresh to retry.';
      });
    }
  }

  List<String> get _hashtags {
    final counts = <String, int>{};
    for (final video in _trending) {
      for (final tag in RecommendationService.hashtagsOf(video)) {
        counts[tag] = (counts[tag] ?? 0) + 1;
      }
    }
    final tags = counts.keys.toList()
      ..sort((a, b) => counts[b]!.compareTo(counts[a]!));
    return tags.take(12).toList();
  }

  List<Video> get _visibleVideos {
    final query = searchController.text.trim().toLowerCase();
    return _trending.where((video) {
      if (_selectedHashtag != null &&
          !RecommendationService.hashtagsOf(video).contains(_selectedHashtag)) {
        return false;
      }
      if (query.isEmpty) return true;
      final haystack =
          '${video.artistSongName ?? ''} ${video.descriptionTags ?? ''} '
                  '${video.audioTrackName ?? ''}'
              .toLowerCase();
      return haystack.contains(query);
    }).toList();
  }

  void _openVideo(Video video) {
    final feed = Get.isRegistered<VideoFeedController>()
        ? Get.find<VideoFeedController>()
        : Get.put(VideoFeedController());
    feed.openVideoInForYou(video);
    Get.to(() => const ForYouVideoScreen());
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF081226),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
              child: Row(
                children: [
                  Expanded(child: _searchBar()),
                  IconButton(
                    tooltip: 'Refresh Explore',
                    onPressed: () {
                      setState(() => _loadingExplore = true);
                      unawaited(_loadExplore());
                    },
                    icon: const Icon(
                      Icons.refresh_rounded,
                      color: Color(0xFF60A5FA),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(child: _body()),
            const UnityBannerWidget(),
          ],
        ),
      ),
    );
  }

  Widget _searchBar() {
    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: Container(
          height: 52,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
          ),
          child: TextField(
            controller: searchController,
            onChanged: (value) {
              controller.searchUsers(value);
              setState(() {});
            },
            style: GoogleFonts.poppins(color: Colors.white, fontSize: 15),
            cursorColor: const Color(0xFF60A5FA),
            decoration: InputDecoration(
              hintText: 'Search creators, videos, #hashtags...',
              hintStyle: GoogleFonts.poppins(
                color: Colors.white70,
                fontSize: 15,
              ),
              border: InputBorder.none,
              prefixIcon: const Icon(
                Icons.search_rounded,
                color: Color(0xFF60A5FA),
                size: 22,
              ),
              suffixIcon: searchController.text.isEmpty
                  ? null
                  : GestureDetector(
                      onTap: () {
                        searchController.clear();
                        controller.searchUsers('');
                        setState(() {});
                      },
                      child: const Icon(
                        Icons.close_rounded,
                        color: Colors.white70,
                        size: 20,
                      ),
                    ),
              contentPadding: const EdgeInsets.symmetric(vertical: 16),
            ),
          ),
        ),
      ),
    );
  }

  Widget _liveTvBanner() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: () => Get.to(() => const LiveTvScreen()),
          child: Ink(
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFFE53935), Color(0xFF8B5CF6)],
              ),
              borderRadius: BorderRadius.circular(18),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Row(
                children: [
                  const Icon(
                    Icons.live_tv_rounded,
                    color: Colors.white,
                    size: 30,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Live Streaming',
                          style: GoogleFonts.poppins(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          'News, sports, movies and more channels',
                          style: GoogleFonts.poppins(
                            color: Colors.white70,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Icon(Icons.chevron_right_rounded, color: Colors.white),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _body() {
    if (_loadingExplore) {
      return const Center(
        child: CircularProgressIndicator(
          color: Color(0xFF60A5FA),
          strokeWidth: 2.5,
        ),
      );
    }
    if (_exploreError != null && _trending.isEmpty) {
      return Center(
        child: Text(
          _exploreError!,
          style: GoogleFonts.poppins(color: Colors.white70),
        ),
      );
    }
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(child: _liveTvBanner()),
        if (_liveStreams.isNotEmpty) ...[
          _sectionTitle('Live now'),
          SliverToBoxAdapter(
            child: SizedBox(
              height: 92,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: _liveStreams.length,
                separatorBuilder: (_, _) => const SizedBox(width: 12),
                itemBuilder: (context, index) {
                  final stream = _liveStreams[index];
                  return GestureDetector(
                    onTap: () =>
                        Get.to(() => LiveStreamViewerScreen(stream: stream)),
                    child: Column(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(2.5),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: const Color(0xFFFF3E67),
                              width: 2.5,
                            ),
                          ),
                          child: ProfileIcon(
                            userId: stream['creator_id']?.toString() ?? '',
                            size: 54,
                          ),
                        ),
                        const SizedBox(height: 4),
                        SizedBox(
                          width: 72,
                          child: Text(
                            stream['title']?.toString() ?? 'Live',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: GoogleFonts.poppins(
                              color: Colors.white70,
                              fontSize: 11,
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ],
        if (_hashtags.isNotEmpty) ...[
          _sectionTitle('Trending hashtags'),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final tag in _hashtags)
                    ChoiceChip(
                      label: Text('#$tag'),
                      selected: _selectedHashtag == tag,
                      onSelected: (selected) => setState(
                        () => _selectedHashtag = selected ? tag : null,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
        SliverToBoxAdapter(
          child: Obx(() {
            if (controller.users.isEmpty) return const SizedBox.shrink();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 18, 16, 6),
                  child: Text(
                    'Creators',
                    style: GoogleFonts.poppins(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                for (final user in controller.users)
                  ListTile(
                    leading: ProfileIcon(userId: user.uid ?? '', size: 48),
                    title: Text(
                      user.displayName,
                      style: GoogleFonts.poppins(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      user.email ?? '',
                      style: GoogleFonts.poppins(
                        color: Colors.white70,
                        fontSize: 12,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: () => Get.to(() => ProfileScreen(userId: user.uid!)),
                  ),
              ],
            );
          }),
        ),
        _sectionTitle(
          _selectedHashtag == null ? 'Trending videos' : '#$_selectedHashtag',
        ),
        if (_visibleVideos.isEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Text(
                'No videos matched. Try another search or hashtag.',
                textAlign: TextAlign.center,
                style: GoogleFonts.poppins(color: Colors.white70),
              ),
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
            sliver: SliverGrid.builder(
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                mainAxisSpacing: 6,
                crossAxisSpacing: 6,
                childAspectRatio: 9 / 14,
              ),
              itemCount: _visibleVideos.length,
              itemBuilder: (context, index) {
                final video = _visibleVideos[index];
                return GestureDetector(
                  onTap: () => _openVideo(video),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if ((video.thumbnailUrl ?? '').isNotEmpty)
                          Image.network(
                            video.thumbnailUrl!,
                            fit: BoxFit.cover,
                            errorBuilder: (_, _, _) => const ColoredBox(
                              color: Color(0xFF14264B),
                              child: Icon(
                                Icons.play_circle_outline_rounded,
                                color: Colors.white54,
                              ),
                            ),
                          )
                        else
                          const ColoredBox(
                            color: Color(0xFF14264B),
                            child: Icon(
                              Icons.play_circle_outline_rounded,
                              color: Colors.white54,
                            ),
                          ),
                        Positioned(
                          left: 6,
                          bottom: 6,
                          child: Row(
                            children: [
                              const Icon(
                                Icons.play_arrow_rounded,
                                color: Colors.white,
                                size: 15,
                              ),
                              Text(
                                '${video.viewsCount ?? 0}',
                                style: GoogleFonts.poppins(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  shadows: const [
                                    Shadow(color: Colors.black, blurRadius: 4),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }

  SliverToBoxAdapter _sectionTitle(String title) => SliverToBoxAdapter(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 10),
      child: Text(
        title,
        style: GoogleFonts.poppins(
          color: Colors.white,
          fontSize: 16,
          fontWeight: FontWeight.w700,
        ),
      ),
    ),
  );
}
