import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:share_plus/share_plus.dart';
import 'package:vibely/controller/comment_controller.dart';
import 'package:vibely/controller/video_feed_controller.dart';
import 'package:vibely/widgets/follow_button.dart';
import 'package:vibely/widgets/profile_icon.dart';
import 'package:vibely/widgets/video_player_item.dart';
import 'package:vibely/widgets/comment_sheet.dart';
import 'package:vibely/authentication/supabase_auth.dart';

class ForYouVideoScreen extends StatefulWidget {
  const ForYouVideoScreen({super.key});

  @override
  State<ForYouVideoScreen> createState() => _ForYouVideoScreenState();
}

class _ForYouVideoScreenState extends State<ForYouVideoScreen> {
  late final VideoFeedController controller;
  final PageController _pageController = PageController();

  @override
  void initState() {
    super.initState();
    controller = Get.put(VideoFeedController());
    controller.fetchVideos();
    Get.put(CommentController(), permanent: true);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final currentUserId = SupabaseAuth.supabase.auth.currentUser?.id ?? "";
    return Scaffold(
      body: Obx(() {
        /// Only show the full-screen spinner on the very first load.
        /// On refresh, keep the existing PageView mounted so its scroll
        /// position/state isn't torn down and reset back to page 0.
        if (controller.isLoading.value && controller.videos.isEmpty) {
          return const Center(child: CircularProgressIndicator());
        }

        if (controller.videos.isEmpty) {
          return const Center(
            child: Text("No videos yet", style: TextStyle(color: Colors.white)),
          );
        }

        return PageView.builder(
          key: const PageStorageKey('for_you_feed'),
          controller: _pageController,
          scrollDirection: Axis.vertical,
          itemCount: controller.videos.length,
          itemBuilder: (context, index) {
            final video = controller.videos[index];

            return Stack(
              children: [
                /// Video
                VideoPlayerItem(
                  videoUrl: video.videoUrl ?? "",
                  videoId: video.id ?? "",
                ),

                /// Top title
                const Positioned(
                  top: 60,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: Text(
                      "For You",
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),

                /// Refresh button
                Positioned(
                  top: 55,
                  right: 10,
                  child: IconButton(
                    onPressed: () => controller.fetchVideos(),
                    icon: const Icon(
                      Icons.refresh,
                      color: Colors.white,
                      size: 28,
                    ),
                  ),
                ),

                /// Right side actions
                Positioned(
                  right: 10,
                  bottom: 120,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      /// Profile icon + Follow
                      if (video.userId != null && video.userId!.isNotEmpty) ...[
                        ProfileIcon(userId: video.userId!, size: 50),
                        const SizedBox(height: 20),

                        /// Hide follow button for your own video
                        if (video.userId != currentUserId)
                          FollowButton(
                            targetUserId: video.userId!,
                            currentUserId: currentUserId,
                          ),

                        const SizedBox(height: 20),
                      ],

                      /// Like button
                      Obx(() {
                        final isLiked =
                            video.id != null && controller.isLiked(video.id!);

                        return IconButton(
                          onPressed: video.id == null
                              ? null
                              : () => controller.toggleLike(video.id!, index),
                          icon: Icon(
                            isLiked ? Icons.favorite : Icons.favorite_border,
                            color: isLiked ? Colors.red : Colors.white,
                            size: 35,
                          ),
                        );
                      }),

                      /// Like count
                      Obx(
                        () => Text(
                          "${controller.videos[index].likesCount ?? 0}",
                          style: const TextStyle(color: Colors.white),
                        ),
                      ),

                      const SizedBox(height: 20),

                      /// Comment button
                      IconButton(
                        onPressed: video.id == null
                            ? null
                            : () {
                                Get.bottomSheet(
                                  CommentSheet(
                                    videoId: video.id!,
                                    userId: currentUserId,
                                  ),
                                  isScrollControlled: true,
                                  backgroundColor: Colors.transparent,
                                );
                              },
                        icon: const Icon(
                          Icons.comment,
                          color: Colors.white,
                          size: 35,
                        ),
                      ),

                      /// Comment count
                      Obx(() {
                        final updatedVideo = controller.videos[index];
                        return Text(
                          "${updatedVideo.commentsCount ?? 0}",
                          style: const TextStyle(color: Colors.white),
                        );
                      }),

                      const SizedBox(height: 20),
                      Column(
                        children: [
                          const Icon(
                            Icons.remove_red_eye,
                            color: Colors.white,
                            size: 35,
                          ),
                          Obx(() {
                            final updatedVideo = controller.videos[index];

                            return Text(
                              "${updatedVideo.viewsCount ?? 0}",
                              style: const TextStyle(color: Colors.white),
                            );
                          }),
                        ],
                      ),
                      const SizedBox(height: 20),

                      /// Share button
                      IconButton(
                        onPressed: () {
                          if (video.videoUrl != null &&
                              video.videoUrl!.isNotEmpty) {
                            SharePlus.instance.share(
                              ShareParams(
                                text:
                                    "${video.videoUrl} "
                              ),
                            );
                          }
                        },
                        icon: const Icon(
                          Icons.share,
                          color: Colors.white,
                          size: 35,
                        ),
                      ),
                    ],
                  ),
                ),

                /// Caption
                Positioned(
                  bottom: 40,
                  left: 12,
                  right: 100,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        video.artistSongName ?? "",
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        video.descriptionTags ?? "",
                        style: const TextStyle(color: Colors.white),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        );
      }),
    );
  }
}