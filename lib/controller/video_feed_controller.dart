import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    show
        PostgresChangeEvent,
        RealtimeChannel,
        RealtimeSubscribeStatus,
        SupabaseClient;
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/models/members_earning.dart';
import 'package:vibely/models/user.dart';
import 'package:vibely/models/video.dart';

class VideoFeedController extends GetxController {
  VideoFeedController({this.autoFetch = true});

  final bool autoFetch;

  SupabaseClient? get _client => SupabaseAuth.maybeClient;
  String get _currentUserId => SupabaseAuth.currentUserId;

  // Separate feed lists so For You and Following never overwrite each other.
  final RxList<Video> forYouVideos = <Video>[].obs;
  RxList<Video> get videos => forYouVideos;

  final RxList<Video> followingVideos = <Video>[].obs;
  final _deletedVideoIds = <String>{};

  void removeDeletedVideo(String id) {
    _deletedVideoIds.add(id);
    forYouVideos.removeWhere((video) => video.id == id);
    followingVideos.removeWhere((video) => video.id == id);
    forYouPageIndex.value = min(
      forYouPageIndex.value,
      max(0, forYouVideos.length - 1),
    );
    followingPageIndex.value = min(
      followingPageIndex.value,
      max(0, followingVideos.length - 1),
    );
  }

  final RxBool isLoadingForYou = false.obs;
  RxBool get isLoading => isLoadingForYou;

  final RxBool isLoadingFollowing = false.obs;

  final RxnString forYouError = RxnString();
  final RxnString followingError = RxnString();
  final RxBool isFollowingListEmpty = false.obs;

  // Feed playback / UI coordination state.
  final RxBool isMuted = false.obs;
  final RxBool isExternallyPaused = false.obs;
  final RxInt forYouPageIndex = 0.obs;
  final RxInt followingPageIndex = 0.obs;

  // Engagement and user caches.
  final RxSet<String> likedVideos = <String>{}.obs;
  final RxSet<String> viewedVideos = <String>{}.obs;
  final RxSet<String> followingUserIds = <String>{}.obs;
  final RxSet<String> followPendingUsers = <String>{}.obs;
  final RxMap<String, int> followerCountsCache = <String, int>{}.obs;
  final RxMap<String, User> usersCache = <String, User>{}.obs;

  final Map<String, Future<User?>> _pendingUserFetches = {};
  RealtimeChannel? _videoInsertChannel;
  bool _hasLoadedForYou = false;
  bool _hasLoadedFollowing = false;
  bool _followingDirty = false;

  @override
  void onInit() {
    super.onInit();
    _restoreLikedVideos();
    if (autoFetch) {
      _subscribeToVideoInserts();
      fetchFollowingIds();
      fetchVideos();
    }
  }

  @override
  void onClose() {
    final client = _client;
    final channel = _videoInsertChannel;
    _videoInsertChannel = null;
    if (client != null && channel != null) {
      unawaited(client.removeChannel(channel));
    }
    super.onClose();
  }

  void _subscribeToVideoInserts() {
    final client = _client;
    final userId = _currentUserId;
    if (client == null || userId.isEmpty || _videoInsertChannel != null) {
      return;
    }

    _videoInsertChannel = client
        .channel('video-feed-$userId')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'videos',
          callback: (payload) => handleVideoInsert(payload.newRecord),
        )
        .subscribe((status, error) {
          if (status == RealtimeSubscribeStatus.channelError ||
              status == RealtimeSubscribeStatus.timedOut) {
            debugPrint(
              'Video feed realtime subscription failed: $status $error',
            );
          }
        });
  }

  void handleVideoInsert(Map<String, dynamic> record) {
    if (record.isEmpty) return;

    final video = Video.fromJson(record);
    final id = video.id;
    if (id == null || id.isEmpty || _deletedVideoIds.contains(id)) return;

    _insertNewestFirst(forYouVideos, video);
    final userId = video.userId;
    if (userId != null && followingUserIds.contains(userId)) {
      _insertNewestFirst(followingVideos, video);
    }
    unawaited(_prefetchUsersForVideos([video]));
  }

  void _insertNewestFirst(RxList<Video> list, Video video) {
    if (list.any((current) => current.id == video.id)) return;

    final videoCreatedAt =
        video.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
    final index = list.indexWhere((current) {
      final currentCreatedAt =
          current.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      return currentCreatedAt.isBefore(videoCreatedAt);
    });
    if (index == -1) {
      list.add(video);
    } else {
      list.insert(index, video);
    }
  }

  Future<void> _restoreLikedVideos() async {
    final uid = _currentUserId;
    if (uid.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList('liked_videos_$uid');
      if (saved != null) {
        likedVideos.assignAll(saved);
      }
    } catch (e) {
      debugPrint("Error restoring liked videos: $e");
    }
  }

  Future<void> _persistLikedVideos() async {
    final uid = _currentUserId;
    if (uid.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('liked_videos_$uid', likedVideos.toList());
    } catch (e) {
      debugPrint("Error persisting liked videos: $e");
    }
  }

  void toggleMute() {
    isMuted.value = !isMuted.value;
  }

  void pauseFeedPlayback() {
    isExternallyPaused.value = true;
  }

  void resumeFeedPlayback() {
    isExternallyPaused.value = false;
  }

  // ============================================================
  // FETCH ALL VIDEOS (FOR YOU)
  // ============================================================

  /// Fetch videos in a new random order, optionally showing a fresh upload first.
  Future<void> fetchVideos({
    bool forceRefresh = false,
    String? prioritizeVideoId,
  }) async {
    if (!forceRefresh && _hasLoadedForYou && forYouVideos.isNotEmpty) {
      return;
    }

    final client = _client;
    if (client == null) return;

    try {
      isLoadingForYou.value = true;
      forYouError.value = null;

      final response = await client
          .from('videos')
          .select()
          .order('created_at', ascending: false);

      final videoList = (response as List)
          .map((e) => Video.fromJson(e))
          .where((video) => !_deletedVideoIds.contains(video.id))
          .toList();

      videoList.shuffle(Random());
      if (prioritizeVideoId != null) {
        final priorityIndex = videoList.indexWhere(
          (video) => video.id == prioritizeVideoId,
        );
        if (priorityIndex > 0) {
          videoList.insert(0, videoList.removeAt(priorityIndex));
        }
      }

      forYouVideos.assignAll(videoList);
      forYouPageIndex.value = 0;
      _hasLoadedForYou = true;

      await Future.wait([
        fetchFollowingIds(),
        _prefetchUsersForVideos(videoList),
      ]);
    } catch (e) {
      debugPrint("Video Fetch Error: $e");
      forYouError.value = "Couldn't load videos. Pull or tap refresh to retry.";
    } finally {
      isLoadingForYou.value = false;
    }
  }

  // ============================================================
  // FOLLOWING IDS & FOLLOW TOGGLE
  // ============================================================

  Future<List<String>> fetchFollowingIds() async {
    final client = _client;
    final uid = _currentUserId;
    if (client == null || uid.isEmpty) {
      isFollowingListEmpty.value = true;
      return const [];
    }

    try {
      final userData = await client
          .from('users')
          .select('following')
          .eq('uid', uid)
          .maybeSingle();

      final following = List<String>.from(userData?['following'] ?? []);
      followingUserIds.assignAll(following);
      isFollowingListEmpty.value = following.isEmpty;
      return following;
    } catch (e) {
      debugPrint("Error fetching following ids: $e");
      return followingUserIds.toList();
    }
  }

  bool isFollowingUser(String targetUserId) =>
      followingUserIds.contains(targetUserId);

  Future<void> toggleFollow(String targetUserId) async {
    final client = _client;
    final uid = _currentUserId;
    if (client == null ||
        uid.isEmpty ||
        targetUserId.isEmpty ||
        targetUserId == uid ||
        followPendingUsers.contains(targetUserId)) {
      return;
    }

    followPendingUsers.add(targetUserId);
    final wasFollowing = followingUserIds.contains(targetUserId);
    final previousCount =
        followerCountsCache[targetUserId] ??
        usersCache[targetUserId]?.followers_count ??
        0;

    // Optimistic update across all visible feed cards.
    if (wasFollowing) {
      followingUserIds.remove(targetUserId);
      followerCountsCache[targetUserId] = (previousCount - 1).clamp(0, 9999999);
    } else {
      followingUserIds.add(targetUserId);
      followerCountsCache[targetUserId] = previousCount + 1;
    }
    isFollowingListEmpty.value = followingUserIds.isEmpty;
    _followingDirty = true;

    try {
      final usersTable = client.from('users');
      final currentUser = await usersTable
          .select('following')
          .eq('uid', uid)
          .maybeSingle();
      final targetUser = await usersTable
          .select('followers_count')
          .eq('uid', targetUserId)
          .maybeSingle();

      if (currentUser == null || targetUser == null) {
        throw Exception('User record not found');
      }

      final following = List<String>.from(currentUser['following'] ?? []);
      int serverFollowersCount = (targetUser['followers_count'] as int?) ?? 0;

      if (wasFollowing) {
        following.remove(targetUserId);
        if (serverFollowersCount > 0) serverFollowersCount -= 1;
      } else {
        if (!following.contains(targetUserId)) {
          following.add(targetUserId);
        }
        serverFollowersCount += 1;
      }

      await usersTable.update({'following': following}).eq('uid', uid);
      await usersTable
          .update({'followers_count': serverFollowersCount})
          .eq('uid', targetUserId);

      followingUserIds.assignAll(following);
      followerCountsCache[targetUserId] = serverFollowersCount;
      isFollowingListEmpty.value = following.isEmpty;

      // Immediately remove unfollowed creator's videos from Following feed if loaded.
      if (wasFollowing && _hasLoadedFollowing) {
        followingVideos.removeWhere((v) => v.userId == targetUserId);
      }
    } catch (e) {
      debugPrint("Error toggling follow: $e");
      // Revert optimistic update on failure.
      if (wasFollowing) {
        followingUserIds.add(targetUserId);
      } else {
        followingUserIds.remove(targetUserId);
      }
      followerCountsCache[targetUserId] = previousCount;
      isFollowingListEmpty.value = followingUserIds.isEmpty;
    } finally {
      followPendingUsers.remove(targetUserId);
    }
  }

  // ============================================================
  // FETCH USER
  // ============================================================

  Future<void> _prefetchUsersForVideos(List<Video> list) async {
    final missingIds = <String>{};
    for (final video in list) {
      final uid = video.userId;
      if (uid != null && uid.isNotEmpty && !usersCache.containsKey(uid)) {
        missingIds.add(uid);
      }
    }
    if (missingIds.isEmpty) return;

    await Future.wait(missingIds.map(getUser));
  }

  Future<User?> getUser(String uid) {
    if (uid.isEmpty) return Future.value(null);
    if (usersCache.containsKey(uid)) {
      return Future.value(usersCache[uid]);
    }
    return _pendingUserFetches.putIfAbsent(uid, () async {
      final client = _client;
      if (client == null) return null;
      try {
        final data = await client
            .from('users')
            .select()
            .eq('uid', uid)
            .maybeSingle();

        if (data == null) return null;

        final user = User.fromMap(data);
        usersCache[uid] = user;
        followerCountsCache.putIfAbsent(uid, () => user.followers_count ?? 0);
        return user;
      } catch (e) {
        debugPrint("Error fetching user $uid: $e");
        return null;
      } finally {
        _pendingUserFetches.remove(uid);
      }
    });
  }

  // ============================================================
  // LIKE
  // ============================================================

  bool isLiked(String videoId) => likedVideos.contains(videoId);

  Video? findVideoById(String videoId, {required bool isFollowingFeed}) {
    final list = isFollowingFeed ? followingVideos : forYouVideos;
    for (final v in list) {
      if (v.id == videoId) return v;
    }
    return null;
  }

  void _updateVideoInBothFeeds(
    String videoId,
    Video Function(Video current) updater,
  ) {
    final fyIndex = forYouVideos.indexWhere((v) => v.id == videoId);
    if (fyIndex != -1) {
      forYouVideos[fyIndex] = updater(forYouVideos[fyIndex]);
      forYouVideos.refresh();
    }

    final flIndex = followingVideos.indexWhere((v) => v.id == videoId);
    if (flIndex != -1) {
      followingVideos[flIndex] = updater(followingVideos[flIndex]);
      followingVideos.refresh();
    }
  }

  Future<void> toggleLike(String videoId, [int? _]) async {
    if (videoId.isEmpty) return;

    final current =
        findVideoById(videoId, isFollowingFeed: false) ??
        findVideoById(videoId, isFollowingFeed: true);
    if (current == null) return;

    final wasLiked = likedVideos.contains(videoId);
    final oldLikes = current.likesCount ?? 0;
    final newLikes = wasLiked ? (oldLikes - 1).clamp(0, 9999999) : oldLikes + 1;

    if (wasLiked) {
      likedVideos.remove(videoId);
    } else {
      likedVideos.add(videoId);
    }

    _updateVideoInBothFeeds(
      videoId,
      (v) => v.copyWith(likesCount: newLikes),
    );
    _persistLikedVideos();

    final client = _client;
    if (client == null) return;

    try {
      await client
          .from('videos')
          .update({"likes_count": newLikes})
          .eq("id", videoId);

      await updateVideoEarnings(videoId);
    } catch (e) {
      debugPrint("Error updating likes_count: $e");
      // Revert optimistic state on failure.
      if (wasLiked) {
        likedVideos.add(videoId);
      } else {
        likedVideos.remove(videoId);
      }
      _updateVideoInBothFeeds(
        videoId,
        (v) => v.copyWith(likesCount: oldLikes),
      );
      _persistLikedVideos();
    }
  }

  // ============================================================
  // COMMENTS
  // ============================================================

  Future<void> incrementCommentsCount(String videoId) async {
    final current =
        findVideoById(videoId, isFollowingFeed: false) ??
        findVideoById(videoId, isFollowingFeed: true);
    if (current == null) return;

    final newCount = (current.commentsCount ?? 0) + 1;

    _updateVideoInBothFeeds(
      videoId,
      (v) => v.copyWith(commentsCount: newCount),
    );

    final client = _client;
    if (client == null) return;

    try {
      await client
          .from('videos')
          .update({"comments_count": newCount})
          .eq("id", videoId);

      await updateVideoEarnings(videoId);
    } catch (e) {
      debugPrint("Error updating comments_count: $e");
    }
  }

  Future<void> decrementCommentsCount(String videoId) async {
    final current =
        findVideoById(videoId, isFollowingFeed: false) ??
        findVideoById(videoId, isFollowingFeed: true);
    if (current == null) return;

    final newCount = ((current.commentsCount ?? 0) - 1).clamp(0, 9999999);

    _updateVideoInBothFeeds(
      videoId,
      (v) => v.copyWith(commentsCount: newCount),
    );

    final client = _client;
    if (client == null) return;

    try {
      await client
          .from('videos')
          .update({"comments_count": newCount})
          .eq("id", videoId);

      await updateVideoEarnings(videoId);
    } catch (e) {
      debugPrint("Error updating comments_count: $e");
    }
  }

  // ============================================================
  // VIDEO VIEWS
  // ============================================================

  /// Increment video views only once per app session.
  Future<void> incrementView(String videoId) async {
    if (videoId.isEmpty || viewedVideos.contains(videoId)) return;
    viewedVideos.add(videoId);

    final current =
        findVideoById(videoId, isFollowingFeed: false) ??
        findVideoById(videoId, isFollowingFeed: true);
    if (current == null) return;

    final newViews = (current.viewsCount ?? 0) + 1;

    _updateVideoInBothFeeds(
      videoId,
      (v) => v.copyWith(viewsCount: newViews),
    );

    final client = _client;
    if (client == null) return;

    try {
      await client
          .from('videos')
          .update({'views_count': newViews})
          .eq('id', videoId);
    } catch (e) {
      debugPrint("View update error: $e");
    }
  }

  // ============================================================
  // FOLLOWING VIDEOS
  // ============================================================

  /// Fetch videos from users the current user follows.
  ///
  /// This feed remains in newest-first order.
  Future<void> fetchFollowingVideos({bool forceRefresh = false}) async {
    if (!forceRefresh && _hasLoadedFollowing && !_followingDirty) {
      return;
    }

    final client = _client;
    if (client == null) return;

    final uid = _currentUserId;
    if (uid.isEmpty) {
      isFollowingListEmpty.value = true;
      followingVideos.clear();
      return;
    }

    try {
      isLoadingFollowing.value = true;
      followingError.value = null;

      final following = await fetchFollowingIds();

      if (following.isEmpty) {
        followingVideos.clear();
        isFollowingListEmpty.value = true;
        _hasLoadedFollowing = true;
        _followingDirty = false;
        return;
      }

      isFollowingListEmpty.value = false;

      final response = await client
          .from('videos')
          .select()
          .inFilter('user_id', following)
          .order('created_at', ascending: false);

      final videoList = (response as List)
          .map((e) => Video.fromJson(e))
          .where((video) => !_deletedVideoIds.contains(video.id))
          .toList();

      followingVideos.assignAll(videoList);
      followingPageIndex.value = 0;
      _hasLoadedFollowing = true;
      _followingDirty = false;

      await _prefetchUsersForVideos(videoList);
    } catch (e) {
      debugPrint("Following Video Fetch Error: $e");
      followingError.value =
          "Couldn't load your following feed. Please try again.";
    } finally {
      isLoadingFollowing.value = false;
    }
  }

  // ============================================================
  // MEMBER EARNINGS
  // ============================================================

  Future<void> updateVideoEarnings(String videoId) async {
    final client = _client;
    if (client == null) return;

    final video =
        findVideoById(videoId, isFollowingFeed: false) ??
        findVideoById(videoId, isFollowingFeed: true);
    if (video == null) return;

    final earnings = MemberEarnings(
      videoId: videoId,
      userId: video.userId,
      likesEarning: (video.likesCount ?? 0) * 0.05,
      commentsEarning: (video.commentsCount ?? 0) * 0.10,
      totalEarning:
          ((video.likesCount ?? 0) * 0.05) +
          ((video.commentsCount ?? 0) * 0.10),
      updatedAt: DateTime.now(),
    );

    try {
      await client
          .from('member_earnings')
          .upsert(earnings.toJson(), onConflict: "video_id");
    } catch (e) {
      debugPrint("Error updating earnings: $e");
    }
  }
}

// ============================================================
// VIDEO COPY WITH
// ============================================================

extension VideoCopyWith on Video {
  Video copyWith({int? likesCount, int? commentsCount, int? viewsCount}) {
    return Video(
      id: id,
      artistSongName: artistSongName,
      descriptionTags: descriptionTags,
      videoUrl: videoUrl,
      thumbnailUrl: thumbnailUrl,
      userId: userId,
      likesCount: likesCount ?? this.likesCount,
      commentsCount: commentsCount ?? this.commentsCount,
      viewsCount: viewsCount ?? this.viewsCount,
      createdAt: createdAt,
    );
  }
}
