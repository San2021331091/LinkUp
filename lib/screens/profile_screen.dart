import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:get/get.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:share_plus/share_plus.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/controller/profile_controller.dart';
import 'package:vibely/screens/admin_panel_screen.dart';
import 'package:vibely/screens/creator_screens.dart';
import 'package:vibely/screens/live_stream_screen.dart';
import 'package:vibely/services/linkup_deep_link_service.dart';
import 'package:vibely/utils/url_opener.dart';
import 'package:vibely/widgets/video_player_item.dart';
import 'package:vibely/widgets/video_post_edit_dialog.dart';

class ProfileScreen extends StatefulWidget {
  final String userId;

  const ProfileScreen({super.key, required this.userId});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  late ProfileController controller;
  late final String currentUserId;

  static String get _profileLinkBaseUrl {
    final configured = dotenv.isInitialized
        ? (dotenv.env['NETLIFY_URL'] ?? '').trim()
        : '';
    return configured.replaceFirst(RegExp(r'/+$'), '');
  }

  @override
  void initState() {
    super.initState();

    // Store logged-in UID separately.
    currentUserId = SupabaseAuth.supabase.auth.currentUser?.id ?? "";

    // Remove any old controller with same tag.
    if (Get.isRegistered<ProfileController>(tag: widget.userId)) {
      Get.delete<ProfileController>(tag: widget.userId);
    }

    controller = Get.put(ProfileController(widget.userId), tag: widget.userId);
  }

  @override
  void dispose() {
    Get.delete<ProfileController>(tag: widget.userId);

    super.dispose();
  }

  String _getProfileLink(String userId) => LinkUpDeepLinkService.profileUri(
    userId: userId,
    baseUrl: _profileLinkBaseUrl,
  ).toString();

  Future<void> _shareProfile() async {
    final name = controller.user.value?.name?.trim();
    final displayName = name == null || name.isEmpty ? 'this' : name;
    final appLink = LinkUpDeepLinkService.profileUri(
      userId: widget.userId,
    ).toString();
    final webLink = _getProfileLink(widget.userId);
    await SharePlus.instance.share(
      ShareParams(text: _profileShareText(displayName, appLink, webLink)),
    );
  }

  Future<void> _editOwnVideo({
    required String videoId,
    required String title,
    required String description,
    required DateTime? createdAt,
  }) async {
    if (currentUserId.isEmpty || currentUserId != widget.userId) return;
    final result = await showDialog<VideoPostEditResult>(
      context: context,
      builder: (_) => VideoPostEditDialog(
        title: title,
        description: description,
        createdAt: createdAt?.toLocal() ?? DateTime.now(),
      ),
    );
    if (result == null || !mounted) return;
    if (result.title.isEmpty) {
      Get.snackbar('Edit failed', 'Video title cannot be empty.');
      return;
    }
    try {
      await controller.updateOwnVideo(
        videoId: videoId,
        title: result.title,
        description: result.description,
        createdAt: result.createdAt,
      );
      Get.snackbar('Saved', 'Your video post was updated.');
    } catch (error) {
      Get.snackbar('Edit failed', error.toString());
    }
  }

  Future<void> _deleteOwnVideo(String videoId) async {
    if (currentUserId.isEmpty || currentUserId != widget.userId) return;
    final shouldDelete = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF172033),
        title: const Text('Delete video post?'),
        content: const Text(
          'This removes the post from LinkUp. The uploaded media file may remain in external storage.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete',style: TextStyle(color:Colors.white),),
          ),
        ],
      ),
    );
    if (shouldDelete != true || !mounted) return;
    try {
      await controller.deleteOwnVideo(videoId);
      Get.snackbar('Deleted', 'Your video post was removed.');
    } catch (error) {
      Get.snackbar('Delete failed', error.toString());
    }
  }

  Future<void> _deleteOwnLiveHistory(String sessionId) async {
    if (currentUserId.isEmpty || currentUserId != widget.userId) return;
    final shouldDelete = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF172033),
        title: const Text('Delete live history?'),
        content: const Text(
          'This removes the ended live session from your profile history.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (shouldDelete != true || !mounted) return;

    try {
      await controller.deleteOwnLiveHistory(sessionId);
      Get.snackbar('Deleted', 'Live session removed from your history.');
    } catch (error) {
      Get.snackbar('Delete failed', error.toString());
    }
  }

  // ============================================================
  // EDIT PROFILE
  // ============================================================

  void _openEditModal() {
    final user = controller.user.value;
    if (user == null) return;

    final nameController = TextEditingController(text: user.name ?? '');

    final imageController = TextEditingController(text: user.image ?? '');

    final fbController = TextEditingController(text: user.facebook ?? '');

    final instaController = TextEditingController(text: user.instagram ?? '');

    final twController = TextEditingController(text: user.twitter ?? '');

    final ytController = TextEditingController(text: user.youtube ?? '');

    Get.dialog(
      AlertDialog(
        title: Text(
          "Edit Profile",
          style: GoogleFonts.acme(
            fontSize: 20,
            color: Colors.white,
            fontWeight: FontWeight.w600,
          ),
        ),
        content: SingleChildScrollView(
          child: Column(
            children: [
              _buildTextField("Name", nameController),
              _buildTextField("Image URL", imageController),
              _buildTextField("Facebook", fbController),
              _buildTextField("Instagram", instaController),
              _buildTextField("Twitter", twController),
              _buildTextField("YouTube", ytController),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Get.back(),
            child: Text(
              "Cancel",
              style: GoogleFonts.acme(
                fontSize: 20,
                color: Colors.white,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          TextButton(
            onPressed: () {
              controller.updateProfile(
                name: nameController.text,
                image: imageController.text,
                facebook: fbController.text,
                instagram: instaController.text,
                twitter: twController.text,
                youtube: ytController.text,
              );

              Get.back();
            },
            child: Text(
              "Save",
              style: GoogleFonts.acme(
                fontSize: 20,
                color: Colors.white,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTextField(String label, TextEditingController c) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: TextField(
        controller: c,
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
        ),
      ),
    );
  }

  // ============================================================
  // BUILD
  // ============================================================

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final isTablet = size.width > 600;
    final crossAxisCount = isTablet ? 4 : 3;
    final gridHPad = isTablet ? size.width * 0.05 : 12.0;

    return Scaffold(
      backgroundColor: const Color(0xFF081226),
      body: Obx(() {
        if (controller.isLoading.value) {
          return const Center(
            child: CircularProgressIndicator(
              color: Color(0xFF60A5FA),
              strokeWidth: 2.5,
            ),
          );
        }

        final user = controller.user.value;

        if (user == null) {
          return Center(
            child: Text(
              "User not found",
              style: GoogleFonts.poppins(color: Colors.white70),
            ),
          );
        }

        final isMe = currentUserId == widget.userId;
        final signedInUser = SupabaseAuth.maybeClient?.auth.currentUser;
        final canOpenAdminPanel =
            isMe && signedInUser?.appMetadata['role'] == 'admin';

        return CustomScrollView(
          slivers: [
            // ── Sliver app bar with cover gradient ──────────────
            SliverAppBar(
              expandedHeight: isTablet ? 240 : 200,
              pinned: true,
              backgroundColor: const Color(0xFF081226),
              leading: Navigator.canPop(context)
                  ? IconButton(
                      icon: const Icon(
                        Icons.arrow_back_ios_new_rounded,
                        color: Colors.white,
                      ),
                      onPressed: () => Navigator.pop(context),
                    )
                  : null,
              actions: [
                IconButton(
                  tooltip: 'Share profile',
                  onPressed: _shareProfile,
                  icon: const Icon(
                    Icons.ios_share_rounded,
                    color: Colors.white,
                  ),
                ),
                if (isMe)
                  IconButton(
                    onPressed: _openEditModal,
                    icon: Container(
                      height: 36,
                      width: 36,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(
                        Icons.edit_rounded,
                        color: Colors.white,
                        size: 18,
                      ),
                    ),
                  ),
              ],
              flexibleSpace: FlexibleSpaceBar(
                background: Container(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        Color(0xFF081226),
                        Color(0xFF14264B),
                        Color(0xFF263B67),
                      ],
                    ),
                  ),
                  child: SafeArea(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const SizedBox(height: 20),
                        // Avatar
                        Container(
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 3),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.3),
                                blurRadius: 20,
                                spreadRadius: 2,
                              ),
                            ],
                          ),
                          child: CircleAvatar(
                            radius: isTablet ? 55 : 46,
                            backgroundImage: user.image != null
                                ? NetworkImage(user.image!) as ImageProvider
                                : null,
                            backgroundColor: const Color(0xFF263B67),
                            child: user.image == null
                                ? Icon(
                                    Icons.person_rounded,
                                    size: isTablet ? 50 : 40,
                                    color: Colors.white70,
                                  )
                                : null,
                          ),
                        ),
                        const SizedBox(height: 10),
                        // Name
                        Text(
                          "${user.name ?? "Username"}${isMe ? " ✦" : ""}",
                          style: GoogleFonts.poppins(
                            color: Colors.white,
                            fontSize: isTablet ? 22 : 18,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          user.email ?? "",
                          style: GoogleFonts.poppins(
                            color: Colors.white70,
                            fontSize: 12,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),

            SliverToBoxAdapter(
              child: Column(
                children: [
                  const SizedBox(height: 20),

                  // ── Stats row ─────────────────────────────────
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      children: [
                        Expanded(
                          child: _StatCard(
                            label: "Followers",
                            value: controller.followers.value,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _StatCard(
                            label: "Likes",
                            value: controller.likes.value,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _StatCard(
                            label: "Videos",
                            value: controller.videos.length,
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 16),

                  // ── Social links ──────────────────────────────
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      _SocialBtn(
                        icon: FontAwesomeIcons.facebook,
                        color: const Color(0xFF1877F2),
                        onTap: () => openLink(user.facebook),
                      ),
                      const SizedBox(width: 12),
                      _SocialBtn(
                        icon: FontAwesomeIcons.instagram,
                        color: const Color(0xFFE1306C),
                        onTap: () => openLink(user.instagram),
                      ),
                      const SizedBox(width: 12),
                      _SocialBtn(
                        icon: FontAwesomeIcons.twitter,
                        color: const Color(0xFF1DA1F2),
                        onTap: () => openLink(user.twitter),
                      ),
                      const SizedBox(width: 12),
                      _SocialBtn(
                        icon: FontAwesomeIcons.youtube,
                        color: const Color(0xFFFF0000),
                        onTap: () => openLink(user.youtube),
                      ),
                    ],
                  ),

                  const SizedBox(height: 20),

                  if (isMe) ...[
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: _InviteFriendsCard(
                        referralCode: controller.user.value?.referralCode,
                        displayName: controller.user.value?.name,
                        appLink: LinkUpDeepLinkService.profileUri(
                          userId: currentUserId,
                        ).toString(),
                        browserLink: _getProfileLink(currentUserId),
                      ),
                    ),
                    const SizedBox(height: 20),
                  ],

                  // ── Action buttons ────────────────────────────
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      alignment: WrapAlignment.center,
                      children: [
                        if (isMe) ...[
                          _ActionButton(
                            icon: Icons.account_balance_wallet_rounded,
                            label: 'My Wallet',
                            gradient: const [
                              Color(0xFF4C1D95),
                              Color(0xFF7C3AED),
                            ],
                            onTap: () => Get.to(() => const WalletScreen()),
                          ),
                          _ActionButton(
                            icon: Icons.analytics_outlined,
                            label: 'Creator Dashboard',
                            gradient: const [
                              Color(0xFF1E3A8A),
                              Color(0xFF3B82F6),
                            ],
                            onTap: () =>
                                Get.to(() => const CreatorDashboardScreen()),
                          ),
                          _ActionButton(
                            icon: Icons.badge_outlined,
                            label: 'Account Info',
                            gradient: const [
                              Color(0xFF164E63),
                              Color(0xFF0891B2),
                            ],
                            onTap: () =>
                                Get.to(() => const AccountInformationScreen()),
                          ),
                          _ActionButton(
                            icon: Icons.notifications_outlined,
                            label: 'Notifications',
                            gradient: const [
                              Color(0xFF6D28D9),
                              Color(0xFF9333EA),
                            ],
                            onTap: () => Get.to(
                              () => const NotificationSettingsScreen(),
                            ),
                          ),
                          _ActionButton(
                            icon: Icons.support_agent_rounded,
                            label: 'Help & Support',
                            gradient: const [
                              Color(0xFF9D174D),
                              Color(0xFFDB2777),
                            ],
                            onTap: () =>
                                Get.to(() => const HelpSupportScreen()),
                          ),
                          if (canOpenAdminPanel)
                            _ActionButton(
                              icon: Icons.admin_panel_settings_rounded,
                              label: 'Admin Panel',
                              gradient: const [
                                Color(0xFF6D28D9),
                                Color(0xFF9333EA),
                              ],
                              onTap: () =>
                                  Get.to(() => const AdminPanelScreen()),
                            ),
                          // Logout
                          _ActionButton(
                            icon: Icons.logout_rounded,
                            label: "Sign Out",
                            gradient: const [
                              Color(0xFF7F1D1D),
                              Color(0xFFEF4444),
                            ],
                            onTap: controller.signOut,
                          ),
                        ],
                      ],
                    ),
                  ),

                  const SizedBox(height: 60),
                  // ── Videos section ────────────────────────────
                  Obx(() {
                    final stream = controller.activeLive.isEmpty
                        ? null
                        : controller.activeLive.first;
                    if (stream == null) return const SizedBox.shrink();
                    return Container(
                      margin: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFF3E67).withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(15),
                        border: Border.all(
                          color: const Color(0xFFFF647F).withValues(alpha: 0.35),
                        ),
                      ),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFF3E67),
                              borderRadius: BorderRadius.circular(30),
                            ),
                            child: Text(
                              'LIVE',
                              style: GoogleFonts.poppins(
                                color: Colors.white,
                                fontSize: 9,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              stream['title']?.toString() ?? 'Live stream',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.poppins(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          if (isMe)
                            Text(
                              'You are live',
                              style: GoogleFonts.poppins(
                                color: Colors.white70,
                                fontSize: 10,
                              ),
                            )
                          else
                            TextButton.icon(
                              onPressed: () => Get.to(
                                () => LiveStreamViewerScreen(stream: stream),
                              ),
                              icon: const Icon(Icons.play_arrow_rounded),
                              label: const Text('Join'),
                            ),
                        ],
                      ),
                    );
                  }),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      children: [
                        Text(
                          isMe
                              ? "Your Videos"
                              : "${user.name ?? "User"}'s Videos",
                          style: GoogleFonts.poppins(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                        const Spacer(),
                        Obx(
                          () => Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(
                                0xFF3B82F6,
                              ).withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              "${controller.videos.length}",
                              style: GoogleFonts.poppins(
                                color: const Color(0xFF60A5FA),
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 12),

                  // ── Video grid ────────────────────────────────
                  Obx(() {
                    if (controller.videos.isEmpty) {
                      return Padding(
                        padding: const EdgeInsets.all(32),
                        child: Column(
                          children: [
                            Icon(
                              Icons.videocam_off_rounded,
                              size: 48,
                              color: Colors.white.withValues(alpha: 0.2),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              "No videos yet",
                              style: GoogleFonts.poppins(
                                color: Colors.white70,
                                fontSize: 15,
                              ),
                            ),
                          ],
                        ),
                      );
                    }

                    return Padding(
                      padding: EdgeInsets.symmetric(horizontal: gridHPad),
                      child: GridView.builder(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        itemCount: controller.videos.length,
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: crossAxisCount,
                          crossAxisSpacing: 6,
                          mainAxisSpacing: 6,
                          childAspectRatio: 9 / 16,
                        ),
                        itemBuilder: (context, index) {
                          final video = controller.videos[index];
                          return ClipRRect(
                            key: ValueKey(video.id),
                            borderRadius: BorderRadius.circular(12),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                VideoPlayerItem(
                                  videoUrl: video.videoUrl ?? "",
                                  videoId: video.id ?? "",
                                  thumbnailUrl: video.thumbnailUrl,
                                  previewOnly: true,
                                  onPreviewTap: () {
                                    Get.to(
                                      () => Scaffold(
                                        backgroundColor: Colors.black,
                                        appBar: AppBar(
                                          backgroundColor: Colors.transparent,
                                          elevation: 0,
                                          title: Text(
                                            video.artistSongName ?? "Video",
                                            style: GoogleFonts.poppins(
                                              color: Colors.white,
                                              fontSize: 16,
                                            ),
                                          ),
                                        ),
                                        extendBodyBehindAppBar: true,
                                        body: VideoPlayerItem(
                                          videoUrl: video.videoUrl ?? "",
                                          videoId: video.id ?? "",
                                          thumbnailUrl: video.thumbnailUrl,
                                          showProgressBar: true,
                                        ),
                                      ),
                                    );
                                  },
                                ),
                                if (isMe)
                                  Positioned(
                                    top: 4,
                                    right: 4,
                                    child: Material(
                                      color: Colors.black54,
                                      shape: const CircleBorder(),
                                      child: PopupMenuButton<String>(
                                        tooltip: 'Manage video post',
                                        icon: const Icon(
                                          Icons.more_vert_rounded,
                                          color: Colors.white,
                                        ),
                                        onSelected: (action) {
                                          if (action == 'edit') {
                                            _editOwnVideo(
                                              videoId: video.id ?? '',
                                              title: video.artistSongName ?? '',
                                              description:
                                                  video.descriptionTags ?? '',
                                              createdAt: video.createdAt,
                                            );
                                          } else if (action == 'delete') {
                                            _deleteOwnVideo(video.id ?? '');
                                          }
                                        },
                                        itemBuilder: (context) => const [
                                          PopupMenuItem(
                                            value: 'edit',
                                            child: Text('Edit post'),
                                          ),
                                          PopupMenuItem(
                                            value: 'delete',
                                            child: Text('Delete post'),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          );
                        },
                      ),
                    );
                  }),

                  Obx(() {
                    final history = controller.liveHistory;
                    if (history.isEmpty) return const SizedBox.shrink();

                    return Padding(
                      padding: const EdgeInsets.fromLTRB(16, 28, 16, 0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(
                                Icons.history_rounded,
                                size: 19,
                                color: Color(0xFFFF647F),
                              ),
                              const SizedBox(width: 7),
                              Text(
                                'Live history',
                                style: GoogleFonts.poppins(
                                  color: Colors.white,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const Spacer(),
                              Text(
                                '${history.length} sessions',
                                style: GoogleFonts.poppins(
                                  color: Colors.white54,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          ...history.map((session) {
                            final createdAt = DateTime.tryParse(
                              session['created_at']?.toString() ?? '',
                            )?.toLocal();
                            final dateLabel = createdAt == null
                                ? 'Date unavailable'
                                : _formatLiveHistoryDate(createdAt);
                            return Container(
                              margin: const EdgeInsets.only(bottom: 8),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 13,
                                vertical: 11,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.055),
                                borderRadius: BorderRadius.circular(13),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.08),
                                ),
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    width: 38,
                                    height: 38,
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFFF3E67)
                                          .withValues(alpha: 0.14),
                                      borderRadius: BorderRadius.circular(11),
                                    ),
                                    child: const Icon(
                                      Icons.videocam_rounded,
                                      color: Color(0xFFFF647F),
                                      size: 20,
                                    ),
                                  ),
                                  const SizedBox(width: 11),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          session['title']?.toString() ??
                                              'Live stream',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: GoogleFonts.poppins(
                                            color: Colors.white,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          'You were live on $dateLabel',
                                          style: GoogleFonts.poppins(
                                            color: Colors.white54,
                                            fontSize: 10,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  if (isMe)
                                    IconButton(
                                      tooltip: 'Delete live history',
                                      onPressed: () =>
                                          _deleteOwnLiveHistory(
                                            session['id']?.toString() ?? '',
                                          ),
                                      visualDensity: VisualDensity.compact,
                                      icon: const Icon(
                                        Icons.delete_outline_rounded,
                                        color: Colors.white70,
                                        size: 19,
                                      ),
                                    )
                                  else
                                    const Icon(
                                      Icons.check_circle_rounded,
                                      color: Color(0xFF45C486),
                                      size: 17,
                                    ),
                                ],
                              ),
                            );
                          }),
                        ],
                      ),
                    );
                  }),

                  const SizedBox(height: 40),
                ],
              ),
            ),
          ],
        );
      }),
    );
  }
}

// ── Stat card ─────────────────────────────────────────────────────────────
String _formatLiveHistoryDate(DateTime date) {
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  final hour = date.hour % 12 == 0 ? 12 : date.hour % 12;
  final minute = date.minute.toString().padLeft(2, '0');
  final period = date.hour >= 12 ? 'PM' : 'AM';
  return '${months[date.month - 1]} ${date.day}, ${date.year} · $hour:$minute $period';
}

class _StatCard extends StatelessWidget {
  final String label;
  final int value;
  const _StatCard({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
      ),
      child: Column(
        children: [
          Text(
            _fmt(value),
            style: GoogleFonts.poppins(
              color: Colors.white,
              fontSize: 20,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: GoogleFonts.poppins(color: Colors.white70, fontSize: 12),
          ),
        ],
      ),
    );
  }

  String _fmt(int v) {
    if (v >= 1000000) return "${(v / 1000000).toStringAsFixed(1)}M";
    if (v >= 1000) return "${(v / 1000).toStringAsFixed(1)}K";
    return "$v";
  }
}

// ── Social button ─────────────────────────────────────────────────────────
class _SocialBtn extends StatelessWidget {
  final FaIconData icon;
  final Color color;
  final VoidCallback onTap;
  const _SocialBtn({
    required this.icon,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 42,
        width: 42,
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.15),
          shape: BoxShape.circle,
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Center(child: FaIcon(icon, color: color, size: 18)),
      ),
    );
  }
}

// ── Action button ─────────────────────────────────────────────────────────
class _ActionButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final List<Color> gradient;
  final VoidCallback onTap;
  const _ActionButton({
    required this.icon,
    required this.label,
    required this.gradient,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        decoration: BoxDecoration(
          gradient: LinearGradient(colors: gradient),
          borderRadius: BorderRadius.circular(14),
          boxShadow: [
            BoxShadow(
              color: gradient.last.withValues(alpha: 0.3),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: Colors.white, size: 18),
            const SizedBox(width: 8),
            Text(
              label,
              style: GoogleFonts.poppins(
                color: Colors.white,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }
}

String _profileShareText(
  String displayName,
  String appLink,
  String browserLink,
) =>
    'View $displayName profile on LinkUp.\n\n'
    'Open in LinkUp: $appLink\n'
    'Browser link: $browserLink';

class _InviteFriendsCard extends StatelessWidget {
  const _InviteFriendsCard({
    this.referralCode,
    required this.displayName,
    required this.appLink,
    required this.browserLink,
  });

  final String? referralCode;
  final String? displayName;
  final String appLink;
  final String browserLink;

  String get _code => referralCode?.trim().isNotEmpty == true
      ? referralCode!.trim()
      : 'Unavailable';

  String get _inviteShareText {
    final name = displayName?.trim();
    final label = name == null || name.isEmpty ? 'this' : name;
    return 'Join $label on LinkUp! Use my 5-digit referral code: $_code\n\n'
        'Open in LinkUp: $appLink\n'
        'Browser link: $browserLink';
  }

  Future<void> _copy(BuildContext context, String value, String label) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('$label copied')));
    }
  }

  Widget _copyField(
    BuildContext context,
    String text,
    String label, {
    bool isCode = false,
  }) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: isCode
            ? Colors.black.withValues(alpha: 0.18)
            : Colors.white.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          const SizedBox(width: 14),
          if (!isCode) ...[
            const Icon(Icons.link, color: Color(0xFFE0D6FF), size: 16),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: isCode ? Colors.white : const Color(0xFFE0D6FF),
                letterSpacing: isCode ? 1.7 : 0,
                fontWeight: isCode ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
          ),
          IconButton(
            tooltip: 'Copy $label',
            onPressed: () => _copy(context, text, label),
            icon: const Icon(Icons.copy_rounded, color: Colors.white, size: 17),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF5738E9), Color(0xFF7744F5)],
        ),
        borderRadius: BorderRadius.circular(18),
        boxShadow: const [
          BoxShadow(
            color: Color(0x443D24D5),
            blurRadius: 14,
            offset: Offset(0, 5),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Row(
            children: [
              CircleAvatar(
                backgroundColor: Color(0xFF805DF8),
                child: Icon(Icons.card_giftcard_rounded, color: Colors.white),
              ),
              SizedBox(width: 11),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Invite Friends',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    'Share LinkUp with your friends',
                    style: TextStyle(color: Color(0xFFE0D6FF), fontSize: 12),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 17),
          const Text(
            'YOUR REFERRAL CODE',
            style: TextStyle(
              color: Color(0xFFE0D6FF),
              fontSize: 10,
              letterSpacing: 1.1,
            ),
          ),
          const SizedBox(height: 5),
          _copyField(context, _code, 'Referral code', isCode: true),
          const SizedBox(height: 9),
          _copyField(context, browserLink, 'Invite link'),
          const SizedBox(height: 10),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: const Color(0xFF542CE8),
            ),
            onPressed: () =>
                SharePlus.instance.share(ShareParams(text: _inviteShareText)),
            icon: const Icon(Icons.share_outlined, size: 18),
            label: const Text('Share Invite'),
          ),
        ],
      ),
    );
  }
}
