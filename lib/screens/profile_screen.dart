import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:get/get.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:share_plus/share_plus.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/controller/profile_controller.dart';
import 'package:vibely/utils/url_opener.dart';
import 'package:vibely/widgets/video_player_item.dart';

class ProfileScreen extends StatefulWidget {
  final String userId;

  const ProfileScreen({super.key, required this.userId});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  late ProfileController controller;
  late final String currentUserId;

  // referral domain.
  static String referralDomain = dotenv.env['NETLIFY_URL']!;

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

  // ============================================================
  // REFERRAL SYSTEM
  // ============================================================
  String _generateReferralCode(String userId) {
    if (userId.isEmpty) {
      return '';
    }

    final bytes = utf8.encode(userId);

    final encoded = base64UrlEncode(
      bytes,
    ).replaceAll('=', '').replaceAll('-', '').replaceAll('_', '').toUpperCase();

    if (encoded.length <= 10) {
      return encoded;
    }

    return encoded.substring(0, 10);
  }

  /// Generates the referral URL.
  String _getReferralLink(String userId) {
    final code = _generateReferralCode(userId);

    return '$referralDomain/r/$code';
  }

  /// Share referral link.
  Future<void> _shareReferral() async {
    if (currentUserId.isEmpty) {
      Get.snackbar(
        'Error',
        'You must be logged in to share a referral.',
        snackPosition: SnackPosition.BOTTOM,
      );
      return;
    }

    final code = _generateReferralCode(currentUserId);
    final referralLink = _getReferralLink(currentUserId);

    await Share.share(
      'Join me on Vibely! 🎉\n\n'
      'Create your Vibely account using my referral link:\n\n'
      '$referralLink\n\n'
      'Referral code: $code',
      subject: 'Join me on Vibely',
    );
  }

  /// Copy referral code.
  Future<void> _copyReferralCode() async {
    if (currentUserId.isEmpty) return;

    final code = _generateReferralCode(currentUserId);

    await Clipboard.setData(ClipboardData(text: code));

    Get.snackbar(
      'Copied!',
      'Your referral code has been copied.',
      snackPosition: SnackPosition.BOTTOM,
      duration: const Duration(seconds: 2),
    );
  }

  /// Copy complete referral link.
  Future<void> _copyReferralLink() async {
    if (currentUserId.isEmpty) return;

    final link = _getReferralLink(currentUserId);

    await Clipboard.setData(ClipboardData(text: link));

    Get.snackbar(
      'Copied!',
      'Referral link copied.',
      snackPosition: SnackPosition.BOTTOM,
      duration: const Duration(seconds: 2),
    );
  }

  /// Referral section shown only on the current user's profile.
  Widget _buildReferralSection() {
    if (currentUserId.isEmpty) {
      return const SizedBox.shrink();
    }

    final code = _generateReferralCode(currentUserId);
    final referralLink = _getReferralLink(currentUserId);

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 20),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF075985), Color(0xFF0369A1), Color(0xFF0284C7)],
        ),
        borderRadius: BorderRadius.circular(22),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.20),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header
          Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: const Icon(
                  Icons.card_giftcard_rounded,
                  color: Colors.white,
                  size: 27,
                ),
              ),

              const SizedBox(width: 13),

              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Invite Friends',
                      style: GoogleFonts.acme(
                        color: Colors.white,
                        fontSize: 21,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'Share Vibely with your friends',
                      style: GoogleFonts.roboto(
                        color: Colors.white70,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),

          const SizedBox(height: 22),

          // Referral code title
          Text(
            'YOUR REFERRAL CODE',
            style: GoogleFonts.roboto(
              color: Colors.white70,
              fontSize: 11,
              fontWeight: FontWeight.bold,
              letterSpacing: 1.3,
            ),
          ),

          const SizedBox(height: 8),

          // Referral code
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
            decoration: BoxDecoration(
              color: Colors.black.withOpacity(0.18),
              borderRadius: BorderRadius.circular(13),
              border: Border.all(color: Colors.white.withOpacity(0.12)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    code,
                    style: GoogleFonts.robotoMono(
                      color: Colors.white,
                      fontSize: 19,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 2,
                    ),
                  ),
                ),

                IconButton(
                  tooltip: 'Copy code',
                  onPressed: _copyReferralCode,
                  icon: const Icon(
                    Icons.copy_rounded,
                    color: Colors.white,
                    size: 21,
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 13),

          // Referral link
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            decoration: BoxDecoration(
              color: Colors.white.withOpacity(0.08),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                const Icon(Icons.link_rounded, color: Colors.white70, size: 19),

                const SizedBox(width: 8),

                Expanded(
                  child: Text(
                    referralLink,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.roboto(
                      color: Colors.white70,
                      fontSize: 12,
                    ),
                  ),
                ),

                IconButton(
                  tooltip: 'Copy link',
                  onPressed: _copyReferralLink,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 35,
                    minHeight: 35,
                  ),
                  icon: const Icon(
                    Icons.copy_rounded,
                    color: Colors.white70,
                    size: 18,
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 16),

          // Share button
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: _shareReferral,
              icon: const Icon(Icons.share_rounded, color: Color(0xFF075985)),
              label: Text(
                'Share Invite',
                style: GoogleFonts.acme(
                  color: const Color(0xFF075985),
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                ),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: const Color(0xFF075985),
                elevation: 0,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(13),
                ),
              ),
            ),
          ),

          const SizedBox(height: 10),

          // Small Play Store information.
          Center(
            child: Text(
              'New users will be directed to Vibely',
              style: GoogleFonts.roboto(color: Colors.white60, fontSize: 11),
            ),
          ),
        ],
      ),
    );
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
    final screenWidth = MediaQuery.of(context).size.width;

    final videoItemSize = (screenWidth - 8) / 3;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          "Profile",
          style: GoogleFonts.acme(
            fontSize: 20,
            color: Colors.white,
            fontWeight: FontWeight.w600,
          ),
        ),
        actions: [
          IconButton(
            onPressed: currentUserId == widget.userId ? _openEditModal : null,
            icon: const Icon(Icons.edit),
          ),
        ],
      ),

      body: Obx(() {
        if (controller.isLoading.value) {
          return const Center(child: CircularProgressIndicator());
        }

        final user = controller.user.value;

        if (user == null) {
          return const Center(child: Text("User not found"));
        }

        final isMe = currentUserId == widget.userId;

        return SingleChildScrollView(
          child: Column(
            children: [
              const SizedBox(height: 20),

              // ==================================================
              // PROFILE IMAGE
              // ==================================================
              CircleAvatar(
                radius: 45,
                backgroundImage: user.image != null
                    ? NetworkImage(user.image!)
                    : null,
                child: user.image == null
                    ? const Icon(Icons.person, size: 40)
                    : null,
              ),

              const SizedBox(height: 10),

              // ==================================================
              // NAME
              // ==================================================
              Text(
                "${user.name ?? "Username"}${isMe ? " (You)" : ""}",
                style: GoogleFonts.aBeeZee(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                ),
              ),

              const SizedBox(height: 10),

              // ==================================================
              // EMAIL
              // ==================================================
              Text(
                "Email:${user.email}",
                style: GoogleFonts.aBeeZee(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),

              const SizedBox(height: 20),

              // ==================================================
              // COUNTS
              // ==================================================
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _countWidget("Followers", controller.followers.value),
                  const SizedBox(width: 25),
                  _countWidget("Likes", controller.likes.value),
                ],
              ),

              const SizedBox(height: 20),

              // ==================================================
              // SOCIAL LINKS
              // ==================================================
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _socialButton(
                    FontAwesomeIcons.facebook,
                    Colors.blue,
                    () => openLink(user.facebook),
                  ),
                  const SizedBox(width: 12),
                  _socialButton(
                    FontAwesomeIcons.instagram,
                    Colors.pink,
                    () => openLink(user.instagram),
                  ),
                  const SizedBox(width: 12),
                  _socialButton(
                    FontAwesomeIcons.twitter,
                    Colors.lightBlue,
                    () => openLink(user.twitter),
                  ),
                  const SizedBox(width: 12),
                  _socialButton(
                    FontAwesomeIcons.youtube,
                    Colors.red,
                    () => openLink(user.youtube),
                  ),
                ],
              ),

              const SizedBox(height: 25),

              // ==================================================
              // REFERRAL SYSTEM
              // ==================================================
              if (isMe) ...[
                _buildReferralSection(),
                const SizedBox(height: 30),
              ],

              // ==================================================
              // LOGOUT
              // ==================================================
              if (isMe)
                ElevatedButton.icon(
                  onPressed: () {
                    controller.signOut();
                  },
                  icon: const Icon(Icons.logout, color: Colors.white),
                  label: Text(
                    "Logout",
                    style: GoogleFonts.acme(
                      fontSize: 16,
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.red,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 10,
                    ),
                  ),
                ),

              const SizedBox(height: 30),

              // ==================================================
              // PERSONAL DASHBOARD
              // ==================================================
              ElevatedButton.icon(
                onPressed: () {
                  openLink(
                    "https://go-user-earning.onrender.com/"
                    "user_earning?user_id=${widget.userId}",
                  );
                },
                icon: const Icon(Icons.dashboard, color: Colors.white),
                label: Text(
                  isMe
                      ? "See your personal dashboard"
                      : "See ${user.name ?? currentUserId}'s personal dashboard",
                  style: GoogleFonts.acme(
                    fontSize: 16,
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color.fromARGB(255, 3, 61, 109),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 10,
                  ),
                ),
              ),

              const SizedBox(height: 50),

              // ==================================================
              // VIDEOS TITLE
              // ==================================================
              Text(
                isMe ? "Your videos" : "${user.name ?? currentUserId}'s Videos",
                style: GoogleFonts.roboto(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                  color: Colors.white,
                ),
              ),

              const SizedBox(height: 20),

              // ==================================================
              // VIDEO GRID
              // ==================================================
              Obx(() {
                if (controller.videos.isEmpty) {
                  return const Padding(
                    padding: EdgeInsets.all(20),
                    child: Text(
                      "No videos yet",
                      style: TextStyle(color: Colors.white),
                    ),
                  );
                }

                return Container(
                  margin: const EdgeInsets.symmetric(horizontal: 40),
                  child: GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: controller.videos.length,
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          crossAxisSpacing: 8,
                          mainAxisSpacing: 8,
                        ),
                    itemBuilder: (context, index) {
                      final video = controller.videos[index];

                      return SizedBox(
                        width: videoItemSize,
                        height: videoItemSize,
                        child: VideoPlayerItem(
                          videoUrl: video.videoUrl ?? "",
                          videoId: video.id ?? "",
                          thumbnailUrl: video.thumbnailUrl,
                        ),
                      );
                    },
                  ),
                );
              }),

              const SizedBox(height: 20),
            ],
          ),
        );
      }),
    );
  }

  // ============================================================
  // COUNT WIDGET
  // ============================================================

  Widget _countWidget(String title, int value) {
    return Column(
      children: [
        Text(
          "$value",
          style: const TextStyle(
            color: Colors.white,
            fontSize: 18,
            fontWeight: FontWeight.bold,
          ),
        ),
        Text(title, style: const TextStyle(color: Colors.white)),
      ],
    );
  }

  // ============================================================
  // SOCIAL BUTTON
  // ============================================================

  Widget _socialButton(FaIconData icon, Color color, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: CircleAvatar(
        backgroundColor: color,
        child: FaIcon(icon, color: Colors.white, size: 18),
      ),
    );
  }
}
