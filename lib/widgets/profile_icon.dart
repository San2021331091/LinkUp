import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/controller/video_feed_controller.dart';
import 'package:vibely/screens/profile_screen.dart';

class ProfileIcon extends StatefulWidget {
  final String userId;
  final double size;
  final bool showBorder;
  final VoidCallback? onTap;

  const ProfileIcon({
    super.key,
    required this.userId,
    this.size = 50,
    this.showBorder = false,
    this.onTap,
  });

  @override
  State<ProfileIcon> createState() => _ProfileIconState();
}

class _ProfileIconState extends State<ProfileIcon> {
  static final Map<String, Map<String, dynamic>> _fallbackCache = {};

  String? _imageUrl;
  String _userName = 'Creator';

  @override
  void initState() {
    super.initState();
    _loadUser();
  }

  @override
  void didUpdateWidget(covariant ProfileIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.userId != widget.userId) {
      _imageUrl = null;
      _userName = 'Creator';
      _loadUser();
    }
  }

  Future<void> _loadUser() async {
    final uid = widget.userId.trim();
    if (uid.isEmpty) return;

    if (Get.isRegistered<VideoFeedController>()) {
      final feedCtrl = Get.find<VideoFeedController>();
      final cached = feedCtrl.usersCache[uid];
      if (cached != null) {
        if (!mounted) return;
        setState(() {
          _imageUrl = (cached.image?.isNotEmpty ?? false) ? cached.image : null;
          _userName = (cached.name?.isNotEmpty ?? false)
              ? cached.name!
              : 'Creator';
        });
        return;
      }
      final fetched = await feedCtrl.getUser(uid);
      if (!mounted || fetched == null) return;
      setState(() {
        _imageUrl = (fetched.image?.isNotEmpty ?? false) ? fetched.image : null;
        _userName = (fetched.name?.isNotEmpty ?? false)
            ? fetched.name!
            : 'Creator';
      });
      return;
    }

    if (_fallbackCache.containsKey(uid)) {
      final cached = _fallbackCache[uid]!;
      if (!mounted) return;
      setState(() {
        _imageUrl = cached['image'] as String?;
        _userName = (cached['name'] as String?) ?? 'Creator';
      });
      return;
    }

    final client = SupabaseAuth.maybeClient;
    if (client == null) return;

    try {
      final response = await client
          .from('users')
          .select('image, name')
          .eq('uid', uid)
          .maybeSingle();

      if (response == null || !mounted) return;
      final img = response['image'] as String?;
      final name = response['name'] as String?;
      final cleanImage = (img != null && img.isNotEmpty) ? img : null;
      final cleanName = (name != null && name.isNotEmpty) ? name : 'Creator';

      _fallbackCache[uid] = {'image': cleanImage, 'name': cleanName};
      setState(() {
        _imageUrl = cleanImage;
        _userName = cleanName;
      });
    } catch (e) {
      debugPrint("Error fetching user $uid: $e");
    }
  }

  void _handleTap() {
    if (widget.onTap != null) {
      widget.onTap!();
      return;
    }
    if (widget.userId.trim().isEmpty) return;
    Get.to(() => ProfileScreen(userId: widget.userId));
  }

  @override
  Widget build(BuildContext context) {
    final avatar = CircleAvatar(
      radius: widget.size / 2,
      backgroundColor: const Color(0xFF263B67),
      backgroundImage: (_imageUrl != null && _imageUrl!.isNotEmpty)
          ? NetworkImage(_imageUrl!)
          : null,
      onBackgroundImageError: (_imageUrl != null && _imageUrl!.isNotEmpty)
          ? (_, _) {}
          : null,
      child: (_imageUrl == null || _imageUrl!.isEmpty)
          ? Icon(
              Icons.person_rounded,
              color: const Color(0xFFD5E5FF),
              size: widget.size * 0.52,
            )
          : null,
    );

    return Tooltip(
      message: _userName,
      child: GestureDetector(
        onTap: _handleTap,
        child: widget.showBorder
            ? Container(
                padding: const EdgeInsets.all(2),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: const LinearGradient(
                    colors: [Color(0xFF3B82F6), Color(0xFF8B5CF6)],
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.4),
                      blurRadius: 8,
                    ),
                  ],
                ),
                child: avatar,
              )
            : avatar,
      ),
    );
  }
}
