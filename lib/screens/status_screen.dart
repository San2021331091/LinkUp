import 'dart:io';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:share_plus/share_plus.dart';
import 'package:vibely/controller/status_controller.dart';
import 'package:vibely/models/status.dart';
import 'package:vibely/screens/profile_screen.dart';
import 'package:vibely/services/linkup_ai_service.dart';
import 'package:vibely/widgets/banner_widget.dart';
import 'package:vibely/widgets/profile_icon.dart';

class StatusScreen extends StatelessWidget {
  const StatusScreen({super.key, this.highlightStatusId});

  /// Opened from a notification: this status is shown first.
  final String? highlightStatusId;

  @override
  Widget build(BuildContext context) {
    final controller = Get.put(StatusController());

    return Scaffold(
      backgroundColor: const Color(0xFF081226),
      appBar: AppBar(
        backgroundColor: const Color(0xFF081226),
        elevation: 0,
        centerTitle: false,
        title: Text(
          'Status',
          style: GoogleFonts.acme(
            color: Colors.white,
            fontWeight: FontWeight.bold,
            fontSize: 24,
          ),
        ),
      ),
      bottomNavigationBar: const BannerAdWidget(),
      body: Obx(() {
        if (controller.isLoading.value && controller.statuses.isEmpty) {
          return const Center(child: CircularProgressIndicator());
        }
        if (controller.statuses.isEmpty) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.forum_outlined,
                  color: Colors.white.withValues(alpha: 0.55),
                  size: 42,
                ),
                const SizedBox(height: 12),
                Text(
                  'No statuses yet',
                  style: GoogleFonts.poppins(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Share a thought or image with your community.',
                  style: GoogleFonts.poppins(
                    color: const Color(0xFFB9C5DA),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          );
        }
        final ordered = [...controller.statuses];
        final highlightId = highlightStatusId;
        if (highlightId != null && highlightId.isNotEmpty) {
          ordered.sort((a, b) {
            if (a.id == highlightId) return -1;
            if (b.id == highlightId) return 1;
            return 0;
          });
        }
        return RefreshIndicator(
          onRefresh: controller.fetchStatuses,
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(vertical: 8),
            itemCount: ordered.length,
            itemBuilder: (context, index) {
              final status = ordered[index];
              return _StatusCard(
                status: status,
                controller: controller,
                onLike: () => controller.likeStatus(status.id),
              );
            },
          ),
        );
      }),
      floatingActionButton: FloatingActionButton(
        backgroundColor: const Color(0xFF2563EB),
        onPressed: () => showComposeSheet(context, controller),
        child: const Icon(Icons.edit, color: Colors.white),
      ),
      floatingActionButtonLocation:
          FloatingActionButtonLocation.miniStartDocked,
    );
  }
}

/// Opens the compose sheet.
Future<void> showComposeSheet(
  BuildContext context,
  StatusController controller, {
  StatusModel? editStatus,
  File? initialImage,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (_) => _ComposeSheet(
      controller: controller,
      editStatus: editStatus,
      initialImage: initialImage,
    ),
  );
}

/// Bottom sheet for writing or editing a status.
class _ComposeSheet extends StatefulWidget {
  final StatusController controller;
  final StatusModel? editStatus;
  final File? initialImage;
  const _ComposeSheet({
    required this.controller,
    this.editStatus,
    this.initialImage,
  });

  @override
  State<_ComposeSheet> createState() => _ComposeSheetState();
}

class _ComposeSheetState extends State<_ComposeSheet> {
  late final TextEditingController _contentCtrl;
  final TextEditingController _statusPromptCtrl = TextEditingController();
  final TextEditingController _imagePromptCtrl = TextEditingController();
  final LinkUpAIService _aiService = LinkUpAIService();
  final _picker = ImagePicker();
  File? _pickedImage;
  String? _existingImageUrl; // kept image from the edited status
  bool _isPosting = false;
  bool _isGeneratingStatus = false;
  bool _isGeneratingImage = false;
  bool _showStatusPrompt = false;
  bool _showImagePrompt = false;

  bool get _isEditing => widget.editStatus != null;

  @override
  void initState() {
    super.initState();
    _pickedImage = widget.initialImage;
    _contentCtrl = TextEditingController(
      text: widget.editStatus?.content ?? '',
    );
    _existingImageUrl = widget.editStatus?.imageUrl;
  }

  @override
  void dispose() {
    _contentCtrl.dispose();
    _statusPromptCtrl.dispose();
    _imagePromptCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickImage() async {
    final picked = await _picker.pickImage(
      source: ImageSource.gallery,
      imageQuality: 80,
    );
    if (picked != null) {
      setState(() {
        _pickedImage = File(picked.path);
        _existingImageUrl = null; // replacing the old image
      });
    }
  }

  Future<void> _writeStatusWithAI() async {
    if (_isGeneratingStatus || _isGeneratingImage || _isPosting) return;
    final direction = _statusPromptCtrl.text.trim();
    if (direction.isEmpty) {
      setState(() {
        _showStatusPrompt = true;
        _showImagePrompt = false;
      });
      return;
    }

    setState(() => _isGeneratingStatus = true);
    try {
      final existingDraft = _contentCtrl.text.trim();
      final instructions = StringBuffer()
        ..writeln('Write one short social media status for LinkUp.')
        ..writeln('Keep it under 280 characters.')
        ..writeln('Return only the status text, without quotes or explanation.')
        ..writeln('User direction: $direction');
      if (existingDraft.isNotEmpty) {
        instructions.writeln('Existing draft to improve: $existingDraft');
      }

      final draft = await _aiService.chat([
        {'role': 'user', 'content': instructions.toString()},
      ]);
      if (!mounted) return;
      _contentCtrl.value = TextEditingValue(
        text: draft,
        selection: TextSelection.collapsed(offset: draft.length),
      );
      _statusPromptCtrl.clear();
      setState(() => _showStatusPrompt = false);
      Get.snackbar(
        'AI draft ready',
        'Review or edit it before posting.',
        snackPosition: SnackPosition.BOTTOM,
      );
    } catch (error) {
      if (mounted) {
        Get.snackbar(
          'Could not create status',
          error.toString(),
          snackPosition: SnackPosition.BOTTOM,
        );
      }
    } finally {
      if (mounted) setState(() => _isGeneratingStatus = false);
    }
  }

  void _toggleStatusPrompt() {
    setState(() {
      _showStatusPrompt = !_showStatusPrompt;
      if (_showStatusPrompt) _showImagePrompt = false;
    });
  }

  void _toggleImagePrompt() {
    setState(() {
      _showImagePrompt = !_showImagePrompt;
      if (_showImagePrompt) _showStatusPrompt = false;
    });
  }

  Widget _buildInlinePrompt({
    required TextEditingController controller,
    required String hint,
    required String actionLabel,
    required bool isBusy,
    required VoidCallback onCancel,
    required VoidCallback onSubmit,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: controller,
            autofocus: true,
            minLines: 1,
            maxLines: 3,
            textCapitalization: TextCapitalization.sentences,
            style: const TextStyle(color: Colors.white),
            decoration: InputDecoration(
              hintText: hint,
              hintStyle: TextStyle(color: Colors.white.withValues(alpha: 0.4)),
              filled: true,
              fillColor: Colors.white.withValues(alpha: 0.07),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
                borderSide: BorderSide(
                  color: Colors.white.withValues(alpha: 0.12),
                ),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
                borderSide: BorderSide(
                  color: Colors.white.withValues(alpha: 0.12),
                ),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
                borderSide: const BorderSide(color: Color(0xFF60A5FA)),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: isBusy ? null : onCancel,
                style: TextButton.styleFrom(foregroundColor: Colors.white70),
                child: const Text('Cancel'),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: isBusy ? null : onSubmit,
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF2563EB),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                icon: isBusy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.auto_awesome, size: 18),
                label: Text(actionLabel),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _generateStatusImageWithAI() async {
    if (_isGeneratingStatus || _isGeneratingImage || _isPosting) return;
    final prompt = _imagePromptCtrl.text.trim();
    if (prompt.isEmpty) {
      setState(() {
        _showImagePrompt = true;
        _showStatusPrompt = false;
      });
      return;
    }

    setState(() => _isGeneratingImage = true);
    try {
      final generated = await _aiService.generateImage(prompt);
      final file = File(
        '${Directory.systemTemp.path}${Platform.pathSeparator}'
        'linkup_status_${DateTime.now().microsecondsSinceEpoch}.${generated.fileExtension}',
      );
      await file.writeAsBytes(generated.bytes, flush: true);
      if (!mounted) return;
      setState(() {
        _pickedImage = file;
        _existingImageUrl = null;
        _showImagePrompt = false;
      });
      _imagePromptCtrl.clear();
      Get.snackbar(
        'Image ready',
        'Review it below before posting your status.',
        snackPosition: SnackPosition.BOTTOM,
      );
    } catch (error) {
      if (mounted) {
        Get.snackbar(
          'Could not create image',
          error.toString(),
          snackPosition: SnackPosition.BOTTOM,
        );
      }
    } finally {
      if (mounted) setState(() => _isGeneratingImage = false);
    }
  }

  Future<void> _submit() async {
    if (_isPosting || _isGeneratingStatus || _isGeneratingImage) return;
    final content = _contentCtrl.text.trim();
    final hasAnyImage =
        _pickedImage != null ||
        (_existingImageUrl != null && _existingImageUrl!.isNotEmpty);

    if (content.isEmpty && !hasAnyImage) {
      Get.snackbar('Error', 'Write something or add an image');
      return;
    }

    setState(() => _isPosting = true);

    // start with whatever image the status already had
    String? imageUrl = _existingImageUrl;

    // if a new image was picked, upload it
    if (_pickedImage != null) {
      imageUrl = await widget.controller.uploadToImgbb(_pickedImage!);
      if (imageUrl == null) {
        if (mounted) setState(() => _isPosting = false);
        return;
      }
    }
    if (!mounted) return;

    final saved = _isEditing
        ? await widget.controller.updateStatus(
            statusId: widget.editStatus!.id,
            content: content.isEmpty ? null : content,
            imageUrl: imageUrl,
          )
        : await widget.controller.createStatus(
            content: content.isEmpty ? null : content,
            imageUrl: imageUrl,
          );
    if (!saved) {
      if (mounted) setState(() => _isPosting = false);
      return;
    }

    if (mounted) {
      setState(() => _isPosting = false);
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final showImage =
        _pickedImage != null ||
        (_existingImageUrl != null && _existingImageUrl!.isNotEmpty);

    return Container(
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF0B1B3A), Color(0xFF081226), Color(0xFF122A52)],
        ),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        border: Border(
          top: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
        ),
      ),
      child: SingleChildScrollView(
        child: Padding(
          padding: EdgeInsets.only(
            left: 16,
            right: 16,
            top: 16,
            bottom: bottomInset + 16,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 16),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.28),
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
              ),
              Text(
                _isEditing ? 'Edit Status' : 'New Status',
                style: GoogleFonts.poppins(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                ),
              ),
              Text(
                'Share a thought or image with your community',
                style: GoogleFonts.poppins(
                  fontSize: 12.5,
                  color: Colors.white70,
                ),
              ),
              const SizedBox(height: 12),

              // ── content field ──
              OutlinedButton.icon(
                onPressed:
                    _isGeneratingStatus || _isGeneratingImage || _isPosting
                    ? null
                    : _toggleStatusPrompt,
                icon: _isGeneratingStatus
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.auto_awesome),
                label: Text(
                  _isGeneratingStatus
                      ? 'Writing status…'
                      : 'Write with Linkup AI',
                ),
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFF93C5FD),
                  backgroundColor: Colors.white.withValues(alpha: 0.05),
                  minimumSize: const Size(double.infinity, 44),
                  side: BorderSide(
                    color: const Color(0xFF60A5FA).withValues(alpha: 0.35),
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              if (_showStatusPrompt)
                _buildInlinePrompt(
                  controller: _statusPromptCtrl,
                  hint: 'What should your status be about?',
                  actionLabel: _isGeneratingStatus
                      ? 'Writing…'
                      : 'Write status',
                  isBusy: _isGeneratingStatus,
                  onCancel: () => setState(() {
                    _showStatusPrompt = false;
                    _statusPromptCtrl.clear();
                  }),
                  onSubmit: _writeStatusWithAI,
                ),
              TextField(
                controller: _contentCtrl,
                maxLines: 4,
                minLines: 3,
                enabled: !_isGeneratingStatus && !_isGeneratingImage,
                textCapitalization: TextCapitalization.sentences,
                style: const TextStyle(color: Colors.white, fontSize: 16),
                decoration: InputDecoration(
                  hintText: "What's on your mind?",
                  hintStyle: TextStyle(
                    color: Colors.white.withValues(alpha: 0.4),
                  ),
                  filled: true,
                  fillColor: Colors.white.withValues(alpha: 0.07),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: BorderSide(
                      color: Colors.white.withValues(alpha: 0.12),
                    ),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: BorderSide(
                      color: Colors.white.withValues(alpha: 0.12),
                    ),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: const BorderSide(color: Color(0xFF60A5FA)),
                  ),
                ),
              ),
              const SizedBox(height: 12),

              // ── image preview / picker ──
              if (showImage) ...[
                Stack(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: _pickedImage != null
                          ? Image.file(
                              _pickedImage!,
                              width: double.infinity,
                              height: 180,
                              fit: BoxFit.cover,
                            )
                          : Image.network(
                              _existingImageUrl!,
                              width: double.infinity,
                              height: 180,
                              fit: BoxFit.cover,
                            ),
                    ),
                    Positioned(
                      top: 8,
                      right: 8,
                      child: GestureDetector(
                        onTap: () => setState(() {
                          _pickedImage = null;
                          _existingImageUrl = null;
                        }),
                        child: const CircleAvatar(
                          radius: 14,
                          backgroundColor: Colors.black54,
                          child: Icon(
                            Icons.close,
                            size: 16,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
              ] else
                OutlinedButton.icon(
                  onPressed:
                      _isGeneratingStatus || _isGeneratingImage || _isPosting
                      ? null
                      : _pickImage,
                  icon: const Icon(Icons.image_outlined),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    backgroundColor: Colors.white.withValues(alpha: 0.05),
                    minimumSize: const Size(double.infinity, 48),
                    side: BorderSide(
                      color: Colors.white.withValues(alpha: 0.22),
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                  label: const Text('Add image'),
                ),

              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed:
                    _isGeneratingStatus || _isGeneratingImage || _isPosting
                    ? null
                    : _toggleImagePrompt,
                icon: _isGeneratingImage
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.auto_awesome),
                label: Text(
                  _showImagePrompt
                      ? 'Hide image prompt'
                      : 'Generate image with LinkUp AI',
                ),
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFF93C5FD),
                  backgroundColor: Colors.white.withValues(alpha: 0.05),
                  minimumSize: const Size(double.infinity, 44),
                  side: BorderSide(
                    color: const Color(0xFF60A5FA).withValues(alpha: 0.35),
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
              ),
              if (_showImagePrompt)
                _buildInlinePrompt(
                  controller: _imagePromptCtrl,
                  hint: 'Describe the image you want to create',
                  actionLabel: _isGeneratingImage
                      ? 'Creating image…'
                      : 'Create image',
                  isBusy: _isGeneratingImage,
                  onCancel: () => setState(() {
                    _showImagePrompt = false;
                    _imagePromptCtrl.clear();
                  }),
                  onSubmit: _generateStatusImageWithAI,
                ),

              const SizedBox(height: 16),

              // ── submit button ──
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed:
                      _isPosting || _isGeneratingStatus || _isGeneratingImage
                      ? null
                      : _submit,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF2563EB),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 15),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                  child: _isPosting
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : Text(
                          _isEditing ? 'Save' : 'Post',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatusCard extends StatelessWidget {
  final StatusModel status;
  final StatusController controller;
  final VoidCallback onLike;

  const _StatusCard({
    required this.status,
    required this.controller,
    required this.onLike,
  });

  String _timeAgo(DateTime date) {
    final diff = DateTime.now().difference(date);
    if (diff.inMinutes < 1) return 'Active just now';
    if (diff.inMinutes < 60) return 'Active ${diff.inMinutes} mins ago';
    if (diff.inHours < 24) return 'Active ${diff.inHours} hours ago';
    return 'Active ${diff.inDays} days ago';
  }

  Future<void> _share() async {
    final user = status.user;
    final buffer = StringBuffer();
    if (user != null) buffer.writeln('${user.displayName} on LinkUp:');
    if (status.content != null && status.content!.isNotEmpty) {
      buffer.writeln(status.content);
    }
    if (status.imageUrl != null && status.imageUrl!.isNotEmpty) {
      buffer.writeln(status.imageUrl);
    }
    final text = buffer.toString().trim();
    if (text.isEmpty) return;
    await SharePlus.instance.share(ShareParams(text: text));
  }

  Future<void> _confirmDelete(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete status?'),
        backgroundColor: const Color(0xFF172443),
        content: Text(
          'This action cannot be undone.',
          style: GoogleFonts.poppins(),
        ),
        actions: [
          TextButton(
            onPressed: () => Get.back(result: false),
            child: Text(
              'Cancel',
              style: GoogleFonts.acme(fontWeight: FontWeight.bold),
            ),
          ),
          TextButton(
            onPressed: () => Get.back(result: true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await controller.deleteStatus(status.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = status.user;
    final isOwner = status.userId == controller.currentUserId;

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
      decoration: BoxDecoration(
        color: const Color(0xFF101B33),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.18),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── header row ──
          Row(
            children: [
              ProfileIcon(userId: status.userId, size: 48, showBorder: true),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    GestureDetector(
                      onTap: () {
                        Get.to(() => ProfileScreen(userId: status.userId));
                      },
                      child: Text(
                        user?.displayName ?? 'Unknown',
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                          color: Colors.white,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _timeAgo(status.createdAt),
                      style: TextStyle(
                        color: const Color(0xFFB9C5DA),
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),

              // ── edit/delete menu: always visible, disabled for non-owners ──
              PopupMenuButton<String>(
                icon: const Icon(Icons.more_vert, color: Colors.white70),
                color: const Color(0xFF172443),
                surfaceTintColor: const Color(0xFF172443),
                enabled:
                    isOwner, // whole button greys out & is untappable for others
                onSelected: (value) {
                  if (value == 'edit') {
                    showComposeSheet(context, controller, editStatus: status);
                  } else if (value == 'delete') {
                    _confirmDelete(context);
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'edit',
                    enabled: isOwner,
                    child: Row(
                      children: [
                        Icon(
                          Icons.edit_outlined,
                          size: 20,
                          color: isOwner ? Colors.white : Colors.grey,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'Edit',
                          style: TextStyle(
                            color: isOwner ? Colors.white : Colors.grey,
                          ),
                        ),
                      ],
                    ),
                  ),
                  PopupMenuItem(
                    value: 'delete',
                    enabled: isOwner,
                    child: Row(
                      children: [
                        Icon(
                          Icons.delete_outline,
                          size: 20,
                          color: isOwner ? Colors.white : Colors.grey,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'Delete',
                          style: TextStyle(
                            color: isOwner ? Colors.white : Colors.grey,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),

          // ── content ──
          if (status.content != null && status.content!.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              status.content!,
              style: const TextStyle(
                fontSize: 16,
                height: 1.5,
                color: Colors.white,
              ),
            ),
          ],

          // ── image ──
          if (status.imageUrl != null && status.imageUrl!.isNotEmpty) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.network(
                status.imageUrl!,
                width: double.infinity,
                fit: BoxFit.cover,
              ),
            ),
          ],

          const SizedBox(height: 12),

          // ── action row ──
          Row(
            children: [
              const Spacer(),
              _ActionIcon(
                icon: Icons.favorite_border,
                count: status.likesCount,
                onTap: onLike,
              ),
              const SizedBox(width: 20),
              _ActionIcon(
                icon: Icons.share_outlined,
                count: status.sharesCount,
                onTap: _share,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ActionIcon extends StatelessWidget {
  final IconData icon;
  final int count;
  final VoidCallback? onTap;

  const _ActionIcon({required this.icon, required this.count, this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Row(
        children: [
          Icon(icon, color: const Color(0xFFCAD5E7), size: 22),
          if (count > 0) ...[
            const SizedBox(width: 4),
            Text('$count', style: const TextStyle(color: Color(0xFFCAD5E7))),
          ],
        ],
      ),
    );
  }
}
