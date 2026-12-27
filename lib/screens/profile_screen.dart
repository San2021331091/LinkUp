import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:get/get.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:share_plus/share_plus.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/controller/profile_controller.dart';
import 'package:vibely/controller/upload_controller.dart';
import 'package:vibely/models/video.dart';
import 'package:vibely/screens/admin_panel_screen.dart';
import 'package:vibely/screens/creator_screens.dart';
import 'package:vibely/screens/live_stream_screen.dart';
import 'package:vibely/services/linkup_ai_service.dart';
import 'package:vibely/services/linkup_deep_link_service.dart';
import 'package:vibely/services/video_download_service.dart';
import 'package:vibely/utils/img_upload.dart';
import 'package:vibely/utils/url_opener.dart';
import 'package:vibely/widgets/video_feed_page.dart';
import 'package:vibely/widgets/video_player_item.dart';
import 'package:vibely/widgets/video_post_edit_dialog.dart';

/// Some accounts have their raw user id (a UUID) saved as their name.
/// Never show that in the UI; it is unreadable and overflows rows.
String _safeDisplayName(String? name, {String fallback = 'LinkUp User'}) {
  final trimmed = name?.trim() ?? '';
  if (trimmed.isEmpty) return fallback;
  final uuid = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );
  return uuid.hasMatch(trimmed) ? fallback : trimmed;
}

class ProfileScreen extends StatefulWidget {
  final String userId;

  const ProfileScreen({super.key, required this.userId});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  late ProfileController controller;
  late final String currentUserId;
  final Set<String> _downloadingVideoIds = {};

  Future<void> _downloadVideo(Video video) async {
    final id = video.id ?? '';
    if (id.isEmpty || _downloadingVideoIds.contains(id)) return;
    setState(() => _downloadingVideoIds.add(id));
    try {
      await VideoDownloadService.instance.download(video);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Video downloaded. Find it in Downloads.'),
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not download this video. Please try again.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _downloadingVideoIds.remove(id));
    }
  }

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
    final displayName = _safeDisplayName(
      controller.user.value?.name,
      fallback: 'this',
    );
    final appLink = LinkUpDeepLinkService.profileUri(
      userId: widget.userId,
    ).toString();
    final webLink = _getProfileLink(widget.userId);
    await SharePlus.instance.share(
      ShareParams(text: _profileShareText(displayName, appLink, webLink)),
    );
  }

  /// Tapping a video on a profile opens this creator's own videos
  /// only (like a Facebook page's reels): swipe/auto-advance moves
  /// through this profile's posts and stops at the last one.
  /// Other creators' videos never appear here; For You is separate.
  void _openVideoInForYou(Video video) {
    final videos = List<Video>.of(controller.videos);
    var startIndex = videos.indexWhere((item) => item.id == video.id);
    if (startIndex < 0) {
      videos.insert(0, video);
      startIndex = 0;
    }
    Get.to(
      () => VideoFeedPage(
        mode: FeedMode.profile,
        profileVideos: videos,
        profileStartIndex: startIndex,
        profileTitle: _safeDisplayName(
          controller.user.value?.name,
          fallback: 'Videos',
        ),
      ),
    );
  }

  Future<void> _editOwnVideo({
    required String videoId,
    required String title,
    required String description,
    required DateTime? createdAt,
    String audioTrackName = '',
    String? thumbnailUrl,
  }) async {
    if (currentUserId.isEmpty || currentUserId != widget.userId) return;
    final result = await showDialog<VideoPostEditResult>(
      context: context,
      builder: (_) => VideoPostEditDialog(
        title: title,
        description: description,
        audioTrackName: audioTrackName,
        thumbnailUrl: thumbnailUrl,
        createdAt: createdAt?.toLocal() ?? DateTime.now(),
      ),
    );
    if (result == null || !mounted) return;
    if (result.title.isEmpty) {
      Get.snackbar('Edit failed', 'Video title cannot be empty.');
      return;
    }
    try {
      String? newVideoUrl;
      String? newThumbnailUrl;
      final replacement = result.replacementVideoPath;
      if (replacement != null) {
        Get.snackbar(
          'Uploading new video',
          'Please wait, the post updates when the upload finishes.',
          duration: const Duration(seconds: 8),
        );
        final uploader = Get.isRegistered<UploadController>()
            ? Get.find<UploadController>()
            : Get.put(UploadController());
        final uploaded = await uploader.uploadVideoWithThumbnail(
          '${videoId}_v${DateTime.now().millisecondsSinceEpoch}',
          replacement,
        );
        newVideoUrl = uploaded['videoUrl'];
        newThumbnailUrl = uploaded['thumbnailUrl'];
      }
      await controller.updateOwnVideo(
        videoId: videoId,
        title: result.title,
        description: result.description,
        audioTrackName: result.audioTrackName,
        videoUrl: newVideoUrl,
        thumbnailUrl: newThumbnailUrl,
        createdAt: result.createdAt,
      );
      Get.snackbar('Saved', 'Your video post was updated.');
    } catch (error) {
      Get.snackbar('Edit failed', 'Please try again in a moment.');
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
            child: const Text('Delete', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (shouldDelete != true || !mounted) return;
    try {
      await controller.deleteOwnVideo(videoId);
      Get.snackbar('Deleted', 'Your video post was removed.');
    } catch (error) {
      Get.snackbar('Delete failed', 'Please try again in a moment.');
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
      Get.snackbar('Delete failed', 'Please try again in a moment.');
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
    final aiPromptController = TextEditingController();
    GeneratedAIImage? generatedImage;
    var generatingImage = false;
    var uploadingImage = false;
    var aiStyle = 'clean digital portrait';
    String? aiError;
    File? pickedPhoto;
    var uploadingPhoto = false;
    String? photoError;
    var savingProfile = false;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          Future<void> pickProfilePhoto(ImageSource source) async {
            if (uploadingPhoto) return;
            final picked = await ImagePicker().pickImage(
              source: source,
              imageQuality: 85,
              maxWidth: 1024,
              maxHeight: 1024,
            );
            if (picked == null) return;
            final file = File(picked.path);
            setDialogState(() {
              pickedPhoto = file;
              uploadingPhoto = true;
              photoError = null;
            });
            final url = await uploadImageToImgBB(file);
            setDialogState(() {
              uploadingPhoto = false;
              if (url == null) {
                photoError =
                    'Photo upload failed. Check your connection and try again.';
              } else {
                imageController.text = url;
                photoError = null;
              }
            });
            if (url != null) {
              Get.snackbar(
                'Profile photo uploaded',
                'Tap Save changes to use this photo.',
              );
            }
          }

          final previewUrl = imageController.text.trim();
          return Container(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(dialogContext).size.height * 0.92,
            ),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color(0xFF0B1B3A),
                  Color(0xFF081226),
                  Color(0xFF122A52),
                ],
              ),
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(28),
              ),
              border: Border(
                top: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
              ),
            ),
            child: SafeArea(
              top: false,
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  20,
                  12,
                  20,
                  20 + MediaQuery.of(dialogContext).viewInsets.bottom,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 44,
                        height: 5,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.28),
                          borderRadius: BorderRadius.circular(99),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Edit Profile',
                                style: GoogleFonts.poppins(
                                  color: Colors.white,
                                  fontSize: 22,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              Text(
                                'Update your photo, name and social links',
                                style: GoogleFonts.poppins(
                                  color: Colors.white70,
                                  fontSize: 12.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          onPressed: () => Navigator.of(dialogContext).pop(),
                          icon: const Icon(
                            Icons.close_rounded,
                            color: Colors.white70,
                          ),
                        ),
                      ],
                    ),
                    _editSectionTitle(
                      'Profile photo',
                      Icons.account_circle_outlined,
                    ),
                    Center(
                      child: Stack(
                        children: [
                          Container(
                            width: 118,
                            height: 118,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: const Color(0xFF60A5FA),
                                width: 3,
                              ),
                              color: const Color(0xFF16294D),
                            ),
                            child: ClipOval(
                              child: pickedPhoto != null
                                  ? Image.file(pickedPhoto!, fit: BoxFit.cover)
                                  : generatedImage != null
                                  ? Image.memory(
                                      generatedImage!.bytes,
                                      fit: BoxFit.cover,
                                    )
                                  : previewUrl.startsWith('http')
                                  ? Image.network(
                                      previewUrl,
                                      fit: BoxFit.cover,
                                      errorBuilder: (_, _, _) => const Icon(
                                        Icons.person_rounded,
                                        color: Colors.white70,
                                        size: 52,
                                      ),
                                    )
                                  : const Icon(
                                      Icons.person_rounded,
                                      color: Colors.white70,
                                      size: 52,
                                    ),
                            ),
                          ),
                          Positioned(
                            right: 2,
                            bottom: 2,
                            child: Material(
                              color: const Color(0xFF2563EB),
                              shape: const CircleBorder(),
                              child: IconButton(
                                tooltip: 'Upload profile photo',
                                onPressed: uploadingPhoto
                                    ? null
                                    : () =>
                                          pickProfilePhoto(ImageSource.gallery),
                                icon: uploadingPhoto
                                    ? const SizedBox(
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Colors.white,
                                        ),
                                      )
                                    : const Icon(
                                        Icons.photo_camera_rounded,
                                        color: Colors.white,
                                        size: 19,
                                      ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: uploadingPhoto
                                ? null
                                : () => pickProfilePhoto(ImageSource.gallery),
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFF2563EB),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 13),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(16),
                              ),
                            ),
                            icon: const Icon(Icons.upload_rounded, size: 19),
                            label: Text(
                              uploadingPhoto ? 'Uploading…' : 'Upload photo',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: uploadingPhoto
                                ? null
                                : () => pickProfilePhoto(ImageSource.camera),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.white,
                              side: BorderSide(
                                color: Colors.white.withValues(alpha: 0.25),
                              ),
                              padding: const EdgeInsets.symmetric(vertical: 13),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(16),
                              ),
                            ),
                            icon: const Icon(
                              Icons.camera_alt_outlined,
                              size: 19,
                            ),
                            label: const Text(
                              'Camera',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (photoError != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        photoError!,
                        style: const TextStyle(
                          color: Colors.redAccent,
                          fontSize: 12,
                        ),
                      ),
                    ],

                    const SizedBox(height: 22),
                    _buildTextField(
                      'Or paste image link',
                      imageController,
                      icon: Icons.link_rounded,
                      hint: 'https://…',
                      keyboardType: TextInputType.url,
                    ),
                    _editSectionTitle('Basic info', Icons.person_outline),
                    _buildTextField(
                      'Name',
                      nameController,
                      icon: Icons.badge_outlined,
                    ),
                    _editSectionTitle(
                      'Generate with LinkUp AI',
                      Icons.auto_awesome_rounded,
                    ),
                    _buildTextField(
                      'Describe your profile image',
                      aiPromptController,
                      icon: Icons.auto_awesome_outlined,
                      hint: 'A smiling creator portrait…',
                    ),
                    Wrap(
                      spacing: 6,
                      children: [
                        for (final style in const [
                          'clean digital portrait',
                          'anime avatar',
                          '3D cartoon avatar',
                          'photorealistic portrait',
                          'cyberpunk portrait',
                        ])
                          ChoiceChip(
                            label: Text(
                              style,
                              style: TextStyle(
                                fontSize: 11,
                                color: aiStyle == style
                                    ? Colors.white
                                    : Colors.white70,
                              ),
                            ),
                            selected: aiStyle == style,
                            selectedColor: const Color(0xFF2563EB),
                            backgroundColor: Colors.white.withValues(
                              alpha: 0.07,
                            ),
                            side: BorderSide(
                              color: Colors.white.withValues(alpha: 0.14),
                            ),
                            showCheckmark: false,
                            onSelected: (_) =>
                                setDialogState(() => aiStyle = style),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (generatedImage != null) ...[
                      Center(
                        child: ClipOval(
                          child: Image.memory(
                            generatedImage!.bytes,
                            width: 110,
                            height: 110,
                            fit: BoxFit.cover,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                    if (aiError != null) ...[
                      Text(
                        aiError!,
                        style: const TextStyle(
                          color: Colors.redAccent,
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: generatingImage
                                ? null
                                : () async {
                                    setDialogState(() {
                                      generatingImage = true;
                                      aiError = null;
                                    });
                                    try {
                                      final image = await LinkUpAIService()
                                          .generateProfileImage(
                                            aiPromptController.text,
                                            style: aiStyle,
                                          );
                                      setDialogState(
                                        () => generatedImage = image,
                                      );
                                    } catch (error) {
                                      setDialogState(
                                        () => aiError = error.toString(),
                                      );
                                    } finally {
                                      setDialogState(
                                        () => generatingImage = false,
                                      );
                                    }
                                  },
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFF2563EB),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 13),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(16),
                              ),
                            ),
                            icon: generatingImage
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(
                                    Icons.auto_awesome_rounded,
                                    size: 18,
                                  ),
                            label: Text(
                              generatedImage == null
                                  ? 'Generate'
                                  : 'Regenerate',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                        if (generatedImage != null) ...[
                          const SizedBox(width: 8),
                          Expanded(
                            child: FilledButton(
                              onPressed: uploadingImage
                                  ? null
                                  : () async {
                                      setDialogState(
                                        () => uploadingImage = true,
                                      );
                                      final url = await uploadImageBytesToImgBB(
                                        generatedImage!.bytes,
                                      );
                                      setDialogState(() {
                                        uploadingImage = false;
                                        if (url == null) {
                                          aiError =
                                              'Could not upload the generated image.';
                                        } else {
                                          imageController.text = url;
                                          aiError = null;
                                        }
                                      });
                                      if (url != null) {
                                        Get.snackbar(
                                          'Profile image ready',
                                          'Tap Save to use the generated image.',
                                        );
                                      }
                                    },
                              style: FilledButton.styleFrom(
                                backgroundColor: const Color(0xFF7C3AED),
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(
                                  vertical: 13,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(16),
                                ),
                              ),
                              child: Text(
                                uploadingImage
                                    ? 'Uploading…'
                                    : 'Use this image',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    _editSectionTitle('Social links', Icons.link_rounded),
                    _buildTextField(
                      'Facebook',
                      fbController,
                      icon: Icons.facebook_rounded,
                      hint: 'facebook.com/yourname',
                      keyboardType: TextInputType.url,
                    ),
                    _buildTextField(
                      'Instagram',
                      instaController,
                      icon: Icons.camera_alt_outlined,
                      hint: 'instagram.com/yourname',
                      keyboardType: TextInputType.url,
                    ),
                    _buildTextField(
                      'Twitter / X',
                      twController,
                      icon: Icons.alternate_email_rounded,
                      hint: 'x.com/yourname',
                      keyboardType: TextInputType.url,
                    ),
                    _buildTextField(
                      'YouTube',
                      ytController,
                      icon: Icons.play_circle_outline_rounded,
                      hint: 'youtube.com/@yourchannel',
                      keyboardType: TextInputType.url,
                    ),
                    const SizedBox(height: 22),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: savingProfile
                                ? null
                                : () => Navigator.of(dialogContext).pop(),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.white70,
                              side: BorderSide(
                                color: Colors.white.withValues(alpha: 0.22),
                              ),
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(16),
                              ),
                            ),
                            child: const Text('Cancel'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 2,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: const LinearGradient(
                                colors: [Color(0xFF2563EB), Color(0xFF7C3AED)],
                              ),
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: Material(
                              color: Colors.transparent,
                              child: InkWell(
                                borderRadius: BorderRadius.circular(16),
                                onTap:
                                    savingProfile ||
                                        uploadingPhoto ||
                                        generatingImage ||
                                        uploadingImage
                                    ? null
                                    : () async {
                                        setDialogState(
                                          () => savingProfile = true,
                                        );
                                        await controller.updateProfile(
                                          name: nameController.text.trim(),
                                          image: imageController.text.trim(),
                                          facebook: fbController.text.trim(),
                                          instagram: instaController.text
                                              .trim(),
                                          twitter: twController.text.trim(),
                                          youtube: ytController.text.trim(),
                                        );
                                        if (dialogContext.mounted) {
                                          Navigator.of(dialogContext).pop();
                                        }
                                      },
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 14,
                                  ),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      if (savingProfile)
                                        const SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Colors.white,
                                          ),
                                        )
                                      else
                                        const Icon(
                                          Icons.check_rounded,
                                          color: Colors.white,
                                          size: 19,
                                        ),
                                      const SizedBox(width: 8),
                                      Flexible(
                                        child: Text(
                                          savingProfile
                                              ? 'Saving…'
                                              : 'Save changes',
                                          style: GoogleFonts.poppins(
                                            color: Colors.white,
                                            fontSize: 14,
                                            fontWeight: FontWeight.w700,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildTextField(
    String label,
    TextEditingController c, {
    IconData? icon,
    String? hint,
    TextInputType? keyboardType,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: TextField(
        controller: c,
        keyboardType: keyboardType,
        style: GoogleFonts.poppins(color: Colors.white, fontSize: 14),
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          labelStyle: GoogleFonts.poppins(color: Colors.white70, fontSize: 13),
          hintStyle: GoogleFonts.poppins(
            color: Colors.white.withValues(alpha: 0.35),
            fontSize: 13,
          ),
          prefixIcon: icon == null
              ? null
              : Icon(icon, color: const Color(0xFF60A5FA), size: 20),
          filled: true,
          fillColor: Colors.white.withValues(alpha: 0.07),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: const BorderSide(color: Color(0xFF60A5FA)),
          ),
        ),
      ),
    );
  }

  Widget _editSectionTitle(String title, IconData icon) {
    return Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 8),
      child: Row(
        children: [
          Icon(icon, color: const Color(0xFF60A5FA), size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              title,
              style: GoogleFonts.poppins(
                color: Colors.white,
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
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
    final isNarrow = size.width < 360;
    // Large system font sizes must not push the header column out of
    // its fixed-height app bar.
    final textScale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.6);
    final crossAxisCount = isTablet ? 4 : (size.width < 320 ? 2 : 3);
    final gridHPad = isTablet ? size.width * 0.05 : (isNarrow ? 8.0 : 12.0);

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
              expandedHeight: (isTablet ? 240 : 200) * textScale,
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
                        SizedBox(height: isNarrow ? 8 : 20),
                        // Avatar (tap your own photo to edit/upload)
                        GestureDetector(
                          onTap: () {
                            final stream = controller.activeLive.isEmpty
                                ? null
                                : controller.activeLive.first;
                            if (stream != null && !isMe) {
                              Get.to(
                                () => LiveStreamViewerScreen(stream: stream),
                              );
                            } else if (isMe) {
                              _openEditModal();
                            }
                          },
                          child: Stack(
                            children: [
                              Container(
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: Colors.white,
                                    width: 3,
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: Colors.black.withValues(
                                        alpha: 0.3,
                                      ),
                                      blurRadius: 20,
                                      spreadRadius: 2,
                                    ),
                                  ],
                                ),
                                child: CircleAvatar(
                                  radius: isTablet ? 55 : (isNarrow ? 38 : 46),
                                  backgroundImage: user.image != null
                                      ? NetworkImage(user.image!)
                                            as ImageProvider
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
                              if (isMe)
                                Positioned(
                                  right: 0,
                                  bottom: 0,
                                  child: Container(
                                    padding: const EdgeInsets.all(6),
                                    decoration: const BoxDecoration(
                                      color: Color(0xFF2563EB),
                                      shape: BoxShape.circle,
                                    ),
                                    child: const Icon(
                                      Icons.photo_camera_rounded,
                                      color: Colors.white,
                                      size: 15,
                                    ),
                                  ),
                                ),
                              Obx(
                                () => controller.activeLive.isEmpty
                                    ? const SizedBox.shrink()
                                    : Positioned(
                                        left: 0,
                                        bottom: 0,
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 7,
                                            vertical: 3,
                                          ),
                                          decoration: BoxDecoration(
                                            color: const Color(0xFFFF3E67),
                                            borderRadius: BorderRadius.circular(
                                              99,
                                            ),
                                            border: Border.all(
                                              color: Colors.white,
                                              width: 1.5,
                                            ),
                                          ),
                                          child: Text(
                                            'LIVE',
                                            style: GoogleFonts.poppins(
                                              color: Colors.white,
                                              fontSize: 9,
                                              fontWeight: FontWeight.w800,
                                            ),
                                          ),
                                        ),
                                      ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 10),
                        // Name
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 24),
                          child: Text(
                            "${_safeDisplayName(user.name)}${isMe ? " ✦" : ""}",
                            style: GoogleFonts.poppins(
                              color: Colors.white,
                              fontSize: isTablet ? 22 : 18,
                              fontWeight: FontWeight.w700,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 24),
                          child: Text(
                            user.email ?? "",
                            style: GoogleFonts.poppins(
                              color: Colors.white70,
                              fontSize: 12,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                          ),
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

                  // ── Live now (Facebook-style, at the top) ─────
                  Obx(() {
                    final stream = controller.activeLive.isEmpty
                        ? null
                        : controller.activeLive.first;
                    if (stream == null) return const SizedBox.shrink();
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      child: GestureDetector(
                        onTap: isMe
                            ? null
                            : () => Get.to(
                                () => LiveStreamViewerScreen(stream: stream),
                              ),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 14,
                          ),
                          decoration: BoxDecoration(
                            gradient: const LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [Color(0xFFFF3E67), Color(0xFF7F1D3A)],
                            ),
                            borderRadius: BorderRadius.circular(18),
                            boxShadow: [
                              BoxShadow(
                                color: const Color(
                                  0xFFFF3E67,
                                ).withValues(alpha: 0.3),
                                blurRadius: 16,
                                offset: const Offset(0, 6),
                              ),
                            ],
                          ),
                          child: Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 5,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(99),
                                ),
                                child: Text(
                                  '● LIVE',
                                  style: GoogleFonts.poppins(
                                    color: const Color(0xFFFF3E67),
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      stream['title']?.toString() ??
                                          'Live stream',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: GoogleFonts.poppins(
                                        color: Colors.white,
                                        fontSize: 14,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    Text(
                                      isMe
                                          ? 'You are live now'
                                          : 'Tap to watch — no code needed',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: GoogleFonts.poppins(
                                        color: Colors.white.withValues(
                                          alpha: 0.85,
                                        ),
                                        fontSize: 11,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (!isMe)
                                const Icon(
                                  Icons.play_circle_fill_rounded,
                                  color: Colors.white,
                                  size: 34,
                                ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }),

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
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      _SocialBtn(
                        icon: FontAwesomeIcons.facebook,
                        color: const Color(0xFF1877F2),
                        onTap: () => openLink(user.facebook),
                      ),
                      _SocialBtn(
                        icon: FontAwesomeIcons.instagram,
                        color: const Color(0xFFE1306C),
                        onTap: () => openLink(user.instagram),
                      ),
                      _SocialBtn(
                        icon: FontAwesomeIcons.twitter,
                        color: const Color(0xFF1DA1F2),
                        onTap: () => openLink(user.twitter),
                      ),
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

                  const SizedBox(height: 36),
                  // ── Videos section ────────────────────────────
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            isMe
                                ? "Your Videos"
                                : "${_safeDisplayName(user.name)}'s Videos",
                            style: GoogleFonts.poppins(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 12),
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
                                  onPreviewTap: () => _openVideoInForYou(video),
                                ),
                                // Download option on every profile video.
                                Positioned(
                                  bottom: 4,
                                  right: 4,
                                  child: Material(
                                    color: Colors.black54,
                                    shape: const CircleBorder(),
                                    child: IconButton(
                                      tooltip: 'Download video',
                                      visualDensity: VisualDensity.compact,
                                      onPressed:
                                          _downloadingVideoIds.contains(
                                            video.id,
                                          )
                                          ? null
                                          : () => _downloadVideo(video),
                                      icon:
                                          _downloadingVideoIds.contains(
                                            video.id,
                                          )
                                          ? const SizedBox(
                                              width: 18,
                                              height: 18,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                                color: Colors.white,
                                              ),
                                            )
                                          : const Icon(
                                              Icons.download_rounded,
                                              color: Colors.white,
                                              size: 20,
                                            ),
                                    ),
                                  ),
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
                                                  video.cleanDescription,
                                              audioTrackName:
                                                  video.feedAudioTrackName ??
                                                  '',
                                              thumbnailUrl: video.thumbnailUrl,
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
                              Expanded(
                                child: Text(
                                  'Live history',
                                  style: GoogleFonts.poppins(
                                    color: Colors.white,
                                    fontSize: 16,
                                    fontWeight: FontWeight.w700,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                '${history.length} sessions',
                                style: GoogleFonts.poppins(
                                  color: Colors.white54,
                                  fontSize: 11,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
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
                                      color: const Color(
                                        0xFFFF3E67,
                                      ).withValues(alpha: 0.14),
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
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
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
                                      onPressed: () => _deleteOwnLiveHistory(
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
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
      ),
      child: Column(
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              _fmt(value),
              style: GoogleFonts.poppins(
                color: Colors.white,
                fontSize: 20,
                fontWeight: FontWeight.w700,
              ),
              maxLines: 1,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: GoogleFonts.poppins(color: Colors.white70, fontSize: 12),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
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
            Flexible(
              child: Text(
                label,
                style: GoogleFonts.poppins(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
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
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Invite Friends',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      'Share LinkUp with your friends',
                      style: TextStyle(color: Color(0xFFE0D6FF), fontSize: 12),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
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
