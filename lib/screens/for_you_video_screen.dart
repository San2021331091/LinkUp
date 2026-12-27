import 'package:flutter/material.dart';
import 'package:vibely/widgets/video_feed_page.dart';

class ForYouVideoScreen extends StatelessWidget {
  final VoidCallback? onSwitchToFollowing;
  final VoidCallback? onSwitchToUpload;

  const ForYouVideoScreen({
    super.key,
    this.onSwitchToFollowing,
    this.onSwitchToUpload,
  });

  @override
  Widget build(BuildContext context) {
    return VideoFeedPage(
      mode: FeedMode.forYou,
      onSwitchToFollowing: onSwitchToFollowing,
      onSwitchToUpload: onSwitchToUpload,
    );
  }
}
