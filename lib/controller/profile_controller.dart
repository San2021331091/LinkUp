import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/controller/authentication_controller.dart';
import 'package:vibely/controller/video_feed_controller.dart';
import 'package:vibely/models/user.dart';
import 'package:vibely/models/video.dart';

class ProfileController extends GetxController {
  final String userId;

  ProfileController(this.userId);

  final user = Rxn<User>();
  final isLoading = true.obs;

  final followers = 0.obs;
  final likes = 0.obs;
  final videos = <Video>[].obs;
  final activeLive = <Map<String, dynamic>>[].obs;
  final liveHistory = <Map<String, dynamic>>[].obs;
  final _deletedVideoIds = <String>{};

  final _authenticationController = Get.put(AuthenticationController());

  @override
  void onInit() {
    super.onInit();
    fetchProfileData();
  }

  /// LOAD EVERYTHING
  Future<void> fetchProfileData() async {
    isLoading.value = true;

    await Future.wait([
      fetchUser(),
      fetchVideos(),
      fetchActiveLive(),
      fetchLiveHistory(),
    ]);

    calculateLikes();
    calculateFollowers();

    isLoading.value = false;
  }

  /// USER INFO
  Future<void> fetchUser() async {
    try {
      final data = await SupabaseAuth.supabase
          .from("users")
          .select()
          .eq("uid", userId)
          .single();

      user.value = User.fromMap(data);
    } catch (e) {
      debugPrint("fetchUser error: $e");
      user.value = null;
    }
  }

  /// VIDEOS
  Future<void> fetchVideos() async {
    try {
      final data = await SupabaseAuth.supabase
          .from("videos")
          .select()
          .eq("user_id", userId)
          .order("created_at", ascending: false);

      videos.value = (data as List)
          .map((v) => Video.fromJson(v))
          .where((video) => !_deletedVideoIds.contains(video.id))
          .toList();
    } catch (e) {
      debugPrint("fetchVideos error: $e");
      videos.clear();
    }
  }

  /// Ended live sessions are saved as profile history, without a replay file.
  Future<void> fetchLiveHistory() async {
    try {
      final data = await SupabaseAuth.supabase
          .from('live_streams')
          .select('id, title, created_at')
          .eq('creator_id', userId)
          .eq('status', 'ended')
          .order('created_at', ascending: false)
          .limit(50);

      liveHistory.assignAll(
        (data as List).map((row) => Map<String, dynamic>.from(row as Map)),
      );
    } catch (error) {
      debugPrint('fetchLiveHistory error: $error');
      liveHistory.clear();
    }
  }

  Future<void> deleteOwnLiveHistory(String sessionId) async {
    final signedInUserId = SupabaseAuth.currentUserId;
    if (signedInUserId.isEmpty || signedInUserId != userId) {
      throw StateError(
        'You can only delete live history from your own profile.',
      );
    }

    final deletedRows = await SupabaseAuth.supabase
        .from('live_streams')
        .delete()
        .eq('id', sessionId)
        .eq('creator_id', signedInUserId)
        .eq('status', 'ended')
        .select('id');

    if (deletedRows.isEmpty) {
      throw StateError('This ended live session could not be deleted.');
    }
    liveHistory.removeWhere(
      (session) => session['id']?.toString() == sessionId,
    );
  }

  Future<void> fetchActiveLive() async {
    try {
      final data = await SupabaseAuth.supabase
          .from('live_streams')
          .select('id, title, creator_id, created_at')
          .eq('creator_id', userId)
          .eq('status', 'live')
          .order('created_at', ascending: false)
          .limit(1);

      activeLive.assignAll(
        (data as List).map((row) => Map<String, dynamic>.from(row as Map)),
      );
    } catch (error) {
      debugPrint('fetchActiveLive error: $error');
      activeLive.clear();
    }
  }

  Future<void> updateOwnVideo({
    required String videoId,
    required String title,
    required String description,
    required DateTime createdAt,
    String? audioTrackName,
    String? videoUrl,
    String? thumbnailUrl,
  }) async {
    try {
      await SupabaseAuth.supabase.rpc(
        'update_own_video_full',
        params: {
          'p_video_id': videoId,
          'p_title': title.trim(),
          'p_description': description.trim(),
          'p_audio_track_name': audioTrackName?.trim(),
          'p_video_url': videoUrl,
          'p_thumbnail_url': thumbnailUrl,
          'p_created_at': createdAt.toUtc().toIso8601String(),
        },
      );
    } catch (error) {
      // Older database without supabase/video_post_edit.sql: title,
      // description and date still save through the old function.
      if (videoUrl != null || audioTrackName != null) {
        throw StateError(
          'Run supabase/video_post_edit.sql in Supabase first, then '
          'replacing the video or audio name will work. ($error)',
        );
      }
      await SupabaseAuth.supabase.rpc(
        'update_own_video',
        params: {
          'p_video_id': videoId,
          'p_title': title.trim(),
          'p_description': description.trim(),
          'p_created_at': createdAt.toUtc().toIso8601String(),
        },
      );
    }
    await fetchVideos();
    calculateLikes();
  }

  Future<void> deleteOwnVideo(String videoId) async {
    await SupabaseAuth.supabase.rpc(
      'delete_own_video',
      params: {'p_video_id': videoId},
    );
    removeDeletedVideo(videoId);
    if (Get.isRegistered<VideoFeedController>()) {
      Get.find<VideoFeedController>().removeDeletedVideo(videoId);
    }
  }

  void removeDeletedVideo(String videoId) {
    _deletedVideoIds.add(videoId);
    videos.removeWhere((video) => video.id == videoId);
    calculateLikes();
  }

  /// CALCULATE TOTAL LIKES
  void calculateLikes() {
    int total = 0;
    for (var v in videos) {
      total += v.likesCount ?? 0;
    }
    likes.value = total;
  }

  /// CALCULATE FOLLOWERS
  void calculateFollowers() {
    followers.value = user.value?.followers_count ?? 0;
  }

  /// UPDATE PROFILE
  Future<void> updateProfile({
    required String name,
    required String image,
    required String facebook,
    required String instagram,
    required String twitter,
    required String youtube,
  }) async {
    try {
      await SupabaseAuth.supabase
          .from("users")
          .update({
            "name": name,
            "image": image,
            "facebook": facebook,
            "instagram": instagram,
            "twitter": twitter,
            "youtube": youtube,
          })
          .eq("uid", userId);

      await fetchUser();
      calculateFollowers();
      Get.snackbar("Success", "Profile Updated");
    } catch (e) {
      Get.snackbar(
        'Profile update failed',
        'Please check your connection and try again.',
      );
    }
  }

  /// LOGOUT
  Future<void> signOut() async {
    await _authenticationController.logout();
  }
}
