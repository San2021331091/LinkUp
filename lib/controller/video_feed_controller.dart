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
import 'package:vibely/services/notification_inbox_service.dart';
import 'package:vibely/services/recommendation_service.dart';
import 'package:vibely/services/recommendation_weights_service.dart';

class VideoFeedController extends GetxController {
  VideoFeedController({this.autoFetch = true, this.loadVideos});

  final Future<List<Video>> Function()? loadVideos;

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
    _pendingNewVideoIds.remove(id);
    pendingNewVideoCount.value = _pendingNewVideoIds.length;
    if (_pinnedForYouVideo?.id == id) _pinnedForYouVideo = null;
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

  /// Bumped when a specific video is opened into For You (profile tap,
  /// shared deep link, notification) so the feed PageView restarts at
  /// that video instead of restoring its previous scroll position.
  final RxInt forYouFeedSession = 0.obs;
  bool _fetchingForYou = false;

  // Explicit navigation takes precedence over background loads. A swipe
  // or a successful manual refresh releases the current selection.
  Video? _pinnedForYouVideo;
  String? get pinnedForYouVideoId => _pinnedForYouVideo?.id;
  int _request = 0;
  int _followingRequest = 0;
  final _recent = <String>{};
  late final Future<void> _historyReady = _restoreRecent();

  Future<void> _restoreRecent() async {
    final uid = _currentUserId;
    if (uid.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList('feed_recent_$uid') ?? const <String>[];
      final newer = _recent.toSet();
      _recent
        ..clear()
        ..addAll(saved.where((id) => !newer.contains(id)))
        ..addAll(newer);
      while (_recent.length > 1000) {
        _recent.remove(_recent.first);
      }
    } catch (error) {
      debugPrint('Could not restore recent posts: $error');
    }
  }

  // A short appearance should affect refresh order without inflating views.
  void _remember(String? id) {
    if (id == null || id.isEmpty) return;
    _recent
      ..remove(id)
      ..add(id);
    while (_recent.length > 1000) {
      _recent.remove(_recent.first);
    }
    final uid = _currentUserId;
    if (uid.isEmpty) return;
    unawaited(() async {
      try {
        await _historyReady;
        final prefs = await SharedPreferences.getInstance();
        await prefs.setStringList('feed_recent_$uid', _recent.toList());
      } catch (error) {
        debugPrint('Could not save recent posts: $error');
      }
    }());
  }

  /// New videos that arrived while watching. They are NOT inserted into
  /// the feed automatically (no auto refresh); the refresh button shows
  /// this count and only tapping it loads them, newest first.
  final RxInt pendingNewVideoCount = 0.obs;
  // Discovery time lets a completed refresh drop stale badge entries
  // (deleted or no longer visible) without losing uploads that arrived
  // while that refresh query was still in flight.
  final Map<String, DateTime> _pendingNewVideoIds = {};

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

  /// A new video was published while the app is open. Do not refresh the
  /// feed under the viewer: only count it, so the refresh button can show
  /// that new videos are waiting. Tapping refresh loads them newest-first.
  void handleVideoInsert(Map<String, dynamic> record) {
    if (record.isEmpty) return;

    final video = Video.fromJson(record);
    final id = video.id;
    if (id == null || id.isEmpty || _deletedVideoIds.contains(id)) return;
    // Your own upload is prioritized by the upload flow itself; it
    // should not also appear as a waiting-new-video badge.
    if (_currentUserId.isNotEmpty && video.userId == _currentUserId) return;
    if (forYouVideos.any((current) => current.id == id)) return;

    if (!_pendingNewVideoIds.containsKey(id)) {
      _pendingNewVideoIds[id] = DateTime.now();
      pendingNewVideoCount.value = _pendingNewVideoIds.length;
    }
  }

  /// Badge-only check for when realtime is unavailable (for example
  /// the videos table is not in the realtime publication). This never
  /// inserts or reorders the feed: new posts still wait for the
  /// refresh button, exactly as with a realtime insert.
  Future<void> checkPendingNewVideos() async {
    final client = _client;
    if (client == null || !_hasLoadedForYou || _fetchingForYou) return;
    try {
      final rows = await client
          .from('videos')
          .select('id, user_id')
          .order('created_at', ascending: false)
          .limit(50);
      final known = forYouVideos.map((video) => video.id).toSet();
      var changed = false;
      for (final row in rows as List) {
        final record = Map<String, dynamic>.from(row as Map);
        final id = record['id']?.toString();
        if (id == null ||
            id.isEmpty ||
            known.contains(id) ||
            _deletedVideoIds.contains(id) ||
            record['user_id']?.toString() == _currentUserId ||
            _pendingNewVideoIds.containsKey(id)) {
          continue;
        }
        _pendingNewVideoIds[id] = DateTime.now();
        changed = true;
      }
      if (changed) {
        pendingNewVideoCount.value = _pendingNewVideoIds.length;
      }
    } catch (error) {
      debugPrint('New-video badge check failed: $error');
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

  /// Opens one video post at the front of the For You feed, TikTok-style:
  /// tapping a video on a profile (or opening a shared LinkUp link) lands
  /// directly on the For You screen with that video playing, and swiping
  /// continues through the rest of the feed.
  void openVideoInForYou(Video video) {
    final id = video.id;
    if (id == null || id.isEmpty) return;
    _deletedVideoIds.remove(id);
    // Pin before any fetch can land: a feed load already in flight
    // (started in onInit) checks the pin when it assigns its results,
    // so it can no longer overwrite this video with the newest upload.
    _pinnedForYouVideo = video;
    _remember(id);
    _pendingNewVideoIds.remove(id);
    pendingNewVideoCount.value = _pendingNewVideoIds.length;
    forYouVideos.assignAll([video, ...forYouVideos.where((v) => v.id != id)]);
    forYouPageIndex.value = 0;
    forYouFeedSession.value++;
    isExternallyPaused.value = false;
    unawaited(_prefetchUsersForVideos([video]));
    if (!_hasLoadedForYou) {
      // Fill the rest of the feed behind the opened video.
      unawaited(fetchVideos());
    }
  }

  /// PageView page changed in For You. Scrolling away from the pinned
  /// (linked) video releases the pin, so a later manual refresh goes
  /// back to recommendations instead of always returning
  /// to the linked video.
  void onForYouPageChanged(int index) {
    if (index < 0 || index >= forYouVideos.length) return;
    forYouPageIndex.value = index;
    _remember(forYouVideos[index].id);
    if (index > 0) _pinnedForYouVideo = null;
  }

  /// Moves [priorityId] to the front of [videos]. If it is missing
  /// from the fetched list but [pinnedVideo] is known, the pinned
  /// video itself is inserted at the front so the linked video is
  /// never lost to a refresh.
  static List<Video> prioritizeVideo(
    List<Video> videos,
    String? priorityId, {
    Video? pinnedVideo,
  }) {
    if (priorityId == null || priorityId.isEmpty) return videos;
    final index = videos.indexWhere((video) => video.id == priorityId);
    if (index > 0) {
      videos.insert(0, videos.removeAt(index));
    } else if (index < 0 && pinnedVideo?.id == priorityId) {
      videos.insert(0, pinnedVideo!);
    }
    return videos;
  }

  /// Orders a manually refreshed feed so refresh visibly changes what
  /// is in front. Ranking alone is deterministic, so without this the
  /// same top video wins every refresh and pull-to-refresh looks
  /// broken. Pending new videos come first (newest first), then
  /// unseen videos in ranked order, then already-seen videos. If
  /// everything has been seen, the video that was in front rotates
  /// away from position 0.
  static List<Video> rotateForRefresh(
    List<Video> ranked, {
    required Set<String> seenIds,
    required Set<String> pendingNewIds,
    String? currentId,
    Iterable<String> leastRecentFirst = const [],
  }) {
    final recency = {for (final (i, id) in leastRecentFirst.indexed) id: i};
    final ids = <String>{};
    final urls = <String>{};
    final pending = <Video>[];
    final unseen = <Video>[];
    final seen = <Video>[];
    for (final video in ranked) {
      final id = video.id;
      if (id == null || id.isEmpty || !ids.add(id)) continue;
      // The same upload can exist as duplicate rows; showing the same
      // file again under another id is what makes a few videos feel
      // like they are coming back constantly.
      final url = video.videoUrl?.trim() ?? '';
      if (url.isNotEmpty && !urls.add(url)) continue;
      if (pendingNewIds.contains(id) && id != currentId) {
        pending.add(video);
      } else if (seenIds.contains(id) ||
          recency.containsKey(id) ||
          id == currentId) {
        seen.add(video);
      } else {
        unseen.add(video);
      }
    }
    pending.sort((a, b) {
      final aDate = a.createdAt;
      final bDate = b.createdAt;
      if (aDate == null && bDate == null) return 0;
      if (aDate == null) return 1;
      if (bDate == null) return -1;
      return bDate.compareTo(aDate);
    });
    if (recency.isNotEmpty) {
      seen.sort((a, b) => (recency[a.id] ?? -1).compareTo(recency[b.id] ?? -1));
    }
    // Spread creators through the unseen block so one prolific creator
    // does not fill the first screenful after every refresh. Rank
    // order is otherwise preserved.
    final diversified = <Video>[];
    final remaining = [...unseen];
    String? lastCreator = pending.isEmpty ? null : pending.last.userId;
    while (remaining.isNotEmpty) {
      var pick = remaining.indexWhere(
        (video) => video.userId == null || video.userId != lastCreator,
      );
      if (pick < 0) pick = 0;
      final video = remaining.removeAt(pick);
      diversified.add(video);
      lastCreator = video.userId;
    }
    final rotated = [...pending, ...diversified, ...seen];
    if (rotated.length < 2) return rotated;
    if (rotated.first.id == currentId && rotated.length > 1) {
      // Everything was already seen: move the front video back so
      // refresh still lands on something different.
      rotated.insert(min(10, rotated.length - 1), rotated.removeAt(0));
    }
    return rotated;
  }

  // ============================================================
  // FETCH ALL VIDEOS (FOR YOU)
  // ============================================================

  /// New posts wait for a manual refresh. A later link takes precedence
  /// over any earlier refresh or upload that is still in flight.
  Future<void> fetchVideos({
    bool forceRefresh = false,
    String? prioritizeVideoId,
    bool manualRefresh = false,
  }) async {
    if (!forceRefresh &&
        !manualRefresh &&
        prioritizeVideoId == null &&
        (_fetchingForYou || (_hasLoadedForYou && forYouVideos.isNotEmpty))) {
      return;
    }
    final client = _client;
    final loader = loadVideos;
    if (client == null && loader == null) return;
    final request = ++_request;
    final fetchStartedAt = DateTime.now();
    final session = forYouFeedSession.value;
    final hadFeed = _hasLoadedForYou;
    _fetchingForYou = true;
    try {
      isLoadingForYou.value = true;
      forYouError.value = null;
      final weightsFuture = client == null
          ? Future.value(RecommendationWeights.initial)
          : RecommendationWeightsService.load();
      final following = fetchFollowingIds();
      final history = _historyReady;
      var videoList = loader != null
          ? await loader()
          : (await client!
                    .from('videos')
                    .select()
                    .order('created_at', ascending: false))
                .map(Video.fromJson)
                .toList();
      await following;
      await history;
      final weights = await weightsFuture;
      if (request != _request || isClosed) return;
      videoList = videoList
          .where((v) => !_deletedVideoIds.contains(v.id))
          .toList();

      final likedCreatorCounts = <String, int>{};
      final likedHashtagCounts = <String, int>{};
      for (final video in videoList) {
        if (!likedVideos.contains(video.id)) continue;
        final creatorId = video.userId;
        if (creatorId != null && creatorId.isNotEmpty) {
          likedCreatorCounts[creatorId] =
              (likedCreatorCounts[creatorId] ?? 0) + 1;
        }
        for (final tag in RecommendationService.hashtagsOf(video)) {
          likedHashtagCounts[tag] = (likedHashtagCounts[tag] ?? 0) + 1;
        }
      }
      videoList = RecommendationService(weights: weights).rank(
        videoList,
        followingIds: followingUserIds.toSet(),
        likedCreatorCounts: likedCreatorCounts,
        likedHashtagCounts: likedHashtagCounts,
        seenVideoIds: viewedVideos.toSet(),
      );
      final openedDuringFetch = session != forYouFeedSession.value;
      final manual = manualRefresh && !openedDuringFetch;
      final currentId = forYouVideos.isEmpty
          ? null
          : forYouVideos[forYouPageIndex.value.clamp(
                  0,
                  forYouVideos.length - 1,
                )]
                .id;
      if (manual) {
        _pinnedForYouVideo = null;
        _remember(currentId);
      }
      final pin = _pinnedForYouVideo;
      final priority =
          pin?.id ?? (openedDuringFetch ? null : prioritizeVideoId);
      videoList = rotateForRefresh(
        videoList,
        seenIds: viewedVideos.toSet(),
        pendingNewIds: _pendingNewVideoIds.keys.toSet(),
        leastRecentFirst: _recent,
        currentId: manual ? currentId : null,
      );
      final fetchedIds = videoList.map((v) => v.id).toSet();
      _pendingNewVideoIds.removeWhere(
        (id, discoveredAt) =>
            fetchedIds.contains(id) || !discoveredAt.isAfter(fetchStartedAt),
      );
      pendingNewVideoCount.value = _pendingNewVideoIds.length;
      prioritizeVideo(videoList, priority, pinnedVideo: pin);

      if ((openedDuringFetch || !hadFeed) &&
          forYouPageIndex.value > 0 &&
          !manual) {
        // The viewer already swiped away while a linked post was loading.
        final existing = forYouVideos.map((v) => v.id).toSet();
        forYouVideos.addAll(videoList.where((v) => !existing.contains(v.id)));
      } else {
        forYouVideos.assignAll(videoList);
        forYouPageIndex.value = 0;
        if (videoList.isNotEmpty) _remember(videoList.first.id);
        if (pin == null && (manual || priority != null)) {
          forYouFeedSession.value++;
        }
      }
      _hasLoadedForYou = true;
      unawaited(_prefetchUsersForVideos(videoList));
    } catch (e) {
      if (request != _request || isClosed) return;
      debugPrint("Video Fetch Error: $e");
      forYouError.value =
          "Couldn't load videos. Tap the refresh button to retry.";
    } finally {
      if (request == _request && !isClosed) {
        _fetchingForYou = false;
        isLoadingForYou.value = false;
      }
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

      // Inbox: tell them they gained a follower (or undo it).
      if (wasFollowing) {
        unawaited(
          NotificationInboxService.remove(
            recipientId: targetUserId,
            type: 'follow',
          ),
        );
      } else {
        unawaited(
          NotificationInboxService.notify(
            recipientId: targetUserId,
            type: 'follow',
          ),
        );
      }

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

  /// Loads author profiles for [list] in batched queries instead of one
  /// request per author. The feed can hold hundreds of videos, so the
  /// old per-author fetch issued hundreds of single-row users queries on
  /// every cold start (the top app query by call count in Supabase).
  /// One `uid IN (...)` query per chunk of 100 authors replaces them;
  /// results land in [usersCache], so later renders never refetch.
  Future<void> _prefetchUsersForVideos(List<Video> list) async {
    final missingIds = <String>{};
    for (final video in list) {
      final uid = video.userId;
      if (uid != null && uid.isNotEmpty && !usersCache.containsKey(uid)) {
        missingIds.add(uid);
      }
    }
    if (missingIds.isEmpty) return;

    final client = _client;
    if (client == null) return;

    final ids = missingIds.toList();
    const chunkSize = 100;
    for (var start = 0; start < ids.length; start += chunkSize) {
      final chunk = ids.sublist(start, min(start + chunkSize, ids.length));
      try {
        final rows = await client.from('users').select().inFilter('uid', chunk);
        for (final row in rows as List) {
          final user = User.fromMap(Map<String, dynamic>.from(row as Map));
          final uid = user.uid;
          if (uid == null || uid.isEmpty) continue;
          usersCache[uid] = user;
          followerCountsCache.putIfAbsent(uid, () => user.followers_count ?? 0);
        }
      } catch (e) {
        debugPrint('Error batch-fetching users: $e');
      }
    }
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

  /// Records a view/like for recommendation training
  /// (recommendation/train_recommendation.py). Best-effort: if the
  /// video_interactions table has not been created yet, this silently
  /// does nothing and never breaks playback or liking.
  void _logInteraction(String videoId, String action, {double? watchSeconds}) {
    final client = _client;
    final uid = _currentUserId;
    if (client == null || uid.isEmpty || videoId.isEmpty) return;
    unawaited(() async {
      try {
        await client.from('video_interactions').insert({
          'user_id': uid,
          'video_id': videoId,
          'action': action,
          'watch_seconds': watchSeconds,
        });
      } catch (_) {
        // Table not created yet, or offline. Training data is optional.
      }
    }());
  }

  /// Logs how long a video was watched before swiping away. This is
  /// the strongest recommendation signal: fast skip (<2s) is negative,
  /// long watch is positive training data for the PyTorch model.
  void logWatch(String videoId, double watchSeconds) {
    if (watchSeconds < 0.5) return;
    final action = watchSeconds < 2
        ? 'skip'
        : watchSeconds >= 15
        ? 'complete'
        : 'view';
    _logInteraction(videoId, action, watchSeconds: watchSeconds);
    // Aggregate skip/complete/watch-time on the video row for ranking.
    final client = _client;
    if (client != null) {
      unawaited(() async {
        try {
          await client.rpc(
            'record_video_watch',
            params: {
              'p_video_id': videoId,
              'p_watch_seconds': watchSeconds,
              'p_action': action,
            },
          );
        } catch (_) {}
      }());
    }
  }

  void logShare(String videoId) {
    _logInteraction(videoId, 'share');
    unawaited(_recordShare(videoId));
  }

  /// Share count + who shared (best-effort until SQL is run).
  Future<void> _recordShare(String videoId) async {
    final current =
        findVideoById(videoId, isFollowingFeed: false) ??
        findVideoById(videoId, isFollowingFeed: true);
    final newShares = (current?.sharesCount ?? 0) + 1;
    _updateVideoInBothFeeds(videoId, (v) => v.copyWith(sharesCount: newShares));
    final client = _client;
    if (client == null) return;
    try {
      await client
          .from('videos')
          .update({'shares_count': newShares})
          .eq('id', videoId);
      if (_currentUserId.isNotEmpty) {
        await client.from('video_shares').insert({
          'video_id': videoId,
          'user_id': _currentUserId,
        });
      }
    } catch (_) {}
  }

  void logComment(String videoId) => _logInteraction(videoId, 'comment');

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
      _logInteraction(videoId, 'like');
    }

    _updateVideoInBothFeeds(videoId, (v) => v.copyWith(likesCount: newLikes));
    _persistLikedVideos();

    final client = _client;
    if (client == null) return;

    try {
      await client
          .from('videos')
          .update({"likes_count": newLikes})
          .eq("id", videoId);

      // Who liked it (best-effort until video_likes_views.sql is run).
      try {
        if (wasLiked) {
          await client
              .from('video_likes')
              .delete()
              .eq('video_id', videoId)
              .eq('user_id', _currentUserId);
        } else if (_currentUserId.isNotEmpty) {
          await client.from('video_likes').upsert({
            'video_id': videoId,
            'user_id': _currentUserId,
          }, onConflict: 'video_id,user_id');
        }
      } catch (_) {}

      // Inbox: tell the creator about the like (or undo it).
      if (wasLiked) {
        unawaited(
          NotificationInboxService.remove(
            recipientId: current.userId,
            type: 'like',
            videoId: videoId,
          ),
        );
      } else {
        unawaited(
          NotificationInboxService.notify(
            recipientId: current.userId,
            type: 'like',
            videoId: videoId,
          ),
        );
      }

      await updateVideoEarnings(videoId);
    } catch (e) {
      debugPrint("Error updating likes_count: $e");
      // Revert optimistic state on failure.
      if (wasLiked) {
        likedVideos.add(videoId);
      } else {
        likedVideos.remove(videoId);
      }
      _updateVideoInBothFeeds(videoId, (v) => v.copyWith(likesCount: oldLikes));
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
    _logInteraction(videoId, 'view');

    final current =
        findVideoById(videoId, isFollowingFeed: false) ??
        findVideoById(videoId, isFollowingFeed: true);
    if (current == null) return;

    final newViews = (current.viewsCount ?? 0) + 1;

    _updateVideoInBothFeeds(videoId, (v) => v.copyWith(viewsCount: newViews));

    final client = _client;
    if (client == null) return;

    try {
      await client
          .from('videos')
          .update({'views_count': newViews})
          .eq('id', videoId);

      // Who viewed it (best-effort until video_likes_views.sql is run).
      if (_currentUserId.isNotEmpty) {
        try {
          await client.from('video_views').upsert({
            'video_id': videoId,
            'user_id': _currentUserId,
            'last_viewed_at': DateTime.now().toUtc().toIso8601String(),
          }, onConflict: 'video_id,user_id');
        } catch (_) {}
      }
    } catch (e) {
      debugPrint("View update error: $e");
    }
  }

  // ============================================================
  // FOLLOWING VIDEOS
  // ============================================================

  /// Fetch videos from users the current user follows.
  ///
  /// Newest unseen posts first; a manual refresh rotates already-seen
  /// posts behind them instead of returning the same newest post.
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
    final request = ++_followingRequest;
    final currentId = followingVideos.isEmpty
        ? null
        : followingVideos[followingPageIndex.value.clamp(
                0,
                followingVideos.length - 1,
              )]
              .id;
    if (forceRefresh) _remember(currentId);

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

      await _historyReady;
      if (request != _followingRequest || isClosed) return;
      final fetched = (response as List)
          .map((e) => Video.fromJson(e))
          .where((video) => !_deletedVideoIds.contains(video.id))
          .toList();
      final videoList = rotateForRefresh(
        fetched,
        seenIds: viewedVideos.toSet(),
        pendingNewIds: const {},
        leastRecentFirst: _recent,
        currentId: forceRefresh ? currentId : null,
      );

      followingVideos.assignAll(videoList);
      followingPageIndex.value = 0;
      if (videoList.isNotEmpty) _remember(videoList.first.id);
      _hasLoadedFollowing = true;
      _followingDirty = false;

      await _prefetchUsersForVideos(videoList);
    } catch (e) {
      if (request != _followingRequest || isClosed) return;
      debugPrint("Following Video Fetch Error: $e");
      followingError.value =
          "Couldn't load your following feed. Please try again.";
    } finally {
      if (request == _followingRequest && !isClosed) {
        isLoadingFollowing.value = false;
      }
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
  Video copyWith({
    int? likesCount,
    int? commentsCount,
    int? viewsCount,
    int? sharesCount,
  }) {
    return Video(
      id: id,
      artistSongName: artistSongName,
      audioTrackName: audioTrackName,
      descriptionTags: descriptionTags,
      videoUrl: videoUrl,
      thumbnailUrl: thumbnailUrl,
      userId: userId,
      likesCount: likesCount ?? this.likesCount,
      commentsCount: commentsCount ?? this.commentsCount,
      viewsCount: viewsCount ?? this.viewsCount,
      sharesCount: sharesCount ?? this.sharesCount,
      skipCount: skipCount,
      completeCount: completeCount,
      avgWatchSeconds: avgWatchSeconds,
      createdAt: createdAt,
    );
  }
}
