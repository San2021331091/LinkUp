import 'package:flutter/material.dart';
import 'package:vibely/widgets/video_feed_page.dart';

class FollowingVideoScreen extends StatelessWidget {
  final VoidCallback? onSwitchToForYou;
  final VoidCallback? onSwitchToDiscover;

  const FollowingVideoScreen({
    super.key,
    this.onSwitchToForYou,
    this.onSwitchToDiscover,
  });

  @override
  Widget build(BuildContext context) {
    return VideoFeedPage(
      mode: FeedMode.following,
      onSwitchToForYou: onSwitchToForYou,
      onSwitchToDiscover: onSwitchToDiscover,
    );
  }
}
