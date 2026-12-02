import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:vibely/controller/comment_controller.dart';
import 'package:vibely/models/comment.dart';
import 'package:vibely/models/user.dart';

class CommentSheet extends StatefulWidget {
  final String videoId;
  final String userId;
  final VoidCallback? onCommentAdded;

  const CommentSheet({
    super.key,
    required this.videoId,
    required this.userId,
    this.onCommentAdded,
  });

  @override
  State<CommentSheet> createState() => _CommentSheetState();
}

class _CommentSheetState extends State<CommentSheet> {
  final TextEditingController controller = TextEditingController();
  final ScrollController scrollController = ScrollController();

  late final CommentController commentController;
  Worker? _commentsWorker;
  bool _isSending = false;

  @override
  void initState() {
    super.initState();
    commentController = Get.isRegistered<CommentController>()
        ? Get.find<CommentController>()
        : Get.put(CommentController(), permanent: true);

    commentController.fetchComments(widget.videoId);

    _commentsWorker = ever(commentController.comments, (_) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && scrollController.hasClients) {
          scrollController.animateTo(
            0.0,
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeOut,
          );
        }
      });
    });
  }

  User getUser(String userId) {
    return commentController.userCache[userId] ??
        User(uid: userId, name: "User");
  }

  @override
  void dispose() {
    _commentsWorker?.dispose();
    controller.dispose();
    scrollController.dispose();
    super.dispose();
  }

  String _formatDate(DateTime dt) {
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';
    final local = dt.toLocal();
    return '${local.year}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
  }

  Future<void> _sendComment() async {
    final text = controller.text.trim();
    if (text.isEmpty || _isSending) return;

    setState(() => _isSending = true);
    try {
      await commentController.addComment(
        videoId: widget.videoId,
        userId: widget.userId,
        text: text,
      );
      controller.clear();
      widget.onCommentAdded?.call();

      if (scrollController.hasClients) {
        scrollController.animateTo(
          0.0,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOut,
        );
      }
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final sheetHeight = (media.size.height * 0.72).clamp(360.0, 680.0);
    final bottomInset = media.viewInsets.bottom;
    final bottomSafe = media.padding.bottom;

    return SafeArea(
      top: false,
      bottom: false,
      child: Center(
        heightFactor: 1.0,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600),
          child: Padding(
            padding: EdgeInsets.only(bottom: bottomInset),
            child: Container(
              height: sheetHeight,
              decoration: BoxDecoration(
                color: const Color(0xFF0F172A),
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(24),
                ),
                border: Border(
                  top: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
                ),
              ),
              child: Obx(() {
                final comments = commentController.comments;
                final isLoading = commentController.isLoading.value;
                final currentUser = getUser(widget.userId);

                return Column(
                  children: [
                    const SizedBox(height: 10),
                    Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Colors.white24,
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      child: Row(
                        children: [
                          Text(
                            "${comments.length} ${comments.length == 1 ? 'Comment' : 'Comments'}",
                            style: GoogleFonts.poppins(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                          const Spacer(),
                          IconButton(
                            onPressed: () => Get.back(),
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(
                              Icons.close_rounded,
                              color: Colors.white70,
                              size: 20,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Divider(
                      height: 1,
                      color: Colors.white.withValues(alpha: 0.08),
                    ),

                    // Comment list
                    Expanded(
                      child: isLoading
                          ? const Center(
                              child: CircularProgressIndicator(
                                color: Color(0xFF60A5FA),
                                strokeWidth: 2.5,
                              ),
                            )
                          : comments.isEmpty
                          ? Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.chat_bubble_outline_rounded,
                                    size: 40,
                                    color: Colors.white.withValues(alpha: 0.2),
                                  ),
                                  const SizedBox(height: 10),
                                  Text(
                                    "No comments yet",
                                    style: GoogleFonts.poppins(
                                      color: Colors.white70,
                                      fontSize: 15,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    "Be the first to share your thoughts",
                                    style: GoogleFonts.poppins(
                                      color: Colors.white70,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ),
                            )
                          : ListView.builder(
                              controller: scrollController,
                              reverse: true,
                              padding: const EdgeInsets.symmetric(
                                vertical: 10,
                                horizontal: 14,
                              ),
                              itemCount: comments.length,
                              itemBuilder: (context, index) {
                                final Comment comment =
                                    comments[comments.length - 1 - index];
                                final user = getUser(comment.userId);
                                final isOwner =
                                    comment.userId == widget.userId &&
                                    widget.userId.isNotEmpty;

                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 12),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      CircleAvatar(
                                        radius: 17,
                                        backgroundColor: const Color(
                                          0xFF1E293B,
                                        ),
                                        backgroundImage:
                                            (user.image != null &&
                                                user.image!.isNotEmpty)
                                            ? NetworkImage(user.image!)
                                            : null,
                                        child:
                                            (user.image == null ||
                                                user.image!.isEmpty)
                                            ? const Icon(
                                                Icons.person_rounded,
                                                size: 18,
                                                color: Colors.white70,
                                              )
                                            : null,
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Container(
                                          padding: const EdgeInsets.all(12),
                                          decoration: BoxDecoration(
                                            color: Colors.white.withValues(
                                              alpha: 0.06,
                                            ),
                                            borderRadius: BorderRadius.circular(
                                              14,
                                            ),
                                            border: Border.all(
                                              color: Colors.white.withValues(
                                                alpha: 0.06,
                                              ),
                                            ),
                                          ),
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Row(
                                                children: [
                                                  Expanded(
                                                    child: Text(
                                                      user.name ?? "User",
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style:
                                                          GoogleFonts.poppins(
                                                            fontWeight:
                                                                FontWeight.w600,
                                                            color: const Color(
                                                              0xFF60A5FA,
                                                            ),
                                                            fontSize: 13,
                                                          ),
                                                    ),
                                                  ),
                                                  Text(
                                                    _formatDate(
                                                      comment.createdAt,
                                                    ),
                                                    style: const TextStyle(
                                                      fontSize: 11,
                                                      color: Colors.white70,
                                                    ),
                                                  ),
                                                  if (isOwner) ...[
                                                    const SizedBox(width: 6),
                                                    GestureDetector(
                                                      onTap: () =>
                                                          _editComment(comment),
                                                      child: const Icon(
                                                        Icons.edit_outlined,
                                                        size: 16,
                                                        color: Colors.white70,
                                                      ),
                                                    ),
                                                    const SizedBox(width: 8),
                                                    GestureDetector(
                                                      onTap: () =>
                                                          commentController
                                                              .deleteComment(
                                                                commentId:
                                                                    comment.id!,
                                                                videoId: widget
                                                                    .videoId,
                                                              ),
                                                      child: const Icon(
                                                        Icons.delete_outline,
                                                        size: 16,
                                                        color: Color(
                                                          0xFFFC8181,
                                                        ),
                                                      ),
                                                    ),
                                                  ],
                                                ],
                                              ),
                                              const SizedBox(height: 5),
                                              Text(
                                                comment.commentText,
                                                style: GoogleFonts.poppins(
                                                  fontSize: 13.5,
                                                  color: Colors.white,
                                                  height: 1.4,
                                                ),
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
                    ),

                    // Input bar
                    Container(
                      padding: EdgeInsets.fromLTRB(
                        12,
                        10,
                        12,
                        10 + (bottomInset > 0 ? 0 : bottomSafe),
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0B1220),
                        border: Border(
                          top: BorderSide(
                            color: Colors.white.withValues(alpha: 0.08),
                          ),
                        ),
                      ),
                      child: Row(
                        children: [
                          CircleAvatar(
                            radius: 17,
                            backgroundColor: const Color(0xFF1E293B),
                            backgroundImage:
                                (currentUser.image != null &&
                                    currentUser.image!.isNotEmpty)
                                ? NetworkImage(currentUser.image!)
                                : null,
                            child:
                                (currentUser.image == null ||
                                    currentUser.image!.isEmpty)
                                ? const Icon(
                                    Icons.person_rounded,
                                    size: 18,
                                    color: Colors.white70,
                                  )
                                : null,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextField(
                              controller: controller,
                              textInputAction: TextInputAction.send,
                              onSubmitted: (_) => _sendComment(),
                              style: GoogleFonts.poppins(
                                fontSize: 14,
                                color: Colors.white,
                              ),
                              cursorColor: const Color(0xFF60A5FA),
                              decoration: InputDecoration(
                                hintText: "Add a comment...",
                                hintStyle: GoogleFonts.poppins(
                                  fontSize: 13.5,
                                  color: Colors.white70,
                                ),
                                isDense: true,
                                filled: true,
                                fillColor: Colors.white.withValues(alpha: 0.07),
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 11,
                                ),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(24),
                                  borderSide: BorderSide(
                                    color: Colors.white.withValues(alpha: 0.1),
                                  ),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(24),
                                  borderSide: BorderSide(
                                    color: Colors.white.withValues(alpha: 0.1),
                                  ),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(24),
                                  borderSide: const BorderSide(
                                    color: Color(0xFF60A5FA),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          GestureDetector(
                            onTap: _sendComment,
                            child: Container(
                              height: 40,
                              width: 40,
                              decoration: const BoxDecoration(
                                gradient: LinearGradient(
                                  colors: [
                                    Color(0xFF3B82F6),
                                    Color(0xFF8B5CF6),
                                  ],
                                ),
                                shape: BoxShape.circle,
                              ),
                              child: _isSending
                                  ? const Padding(
                                      padding: EdgeInsets.all(10),
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white,
                                      ),
                                    )
                                  : const Icon(
                                      Icons.send_rounded,
                                      color: Colors.white,
                                      size: 18,
                                    ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                );
              }),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _editComment(Comment comment) async {
    final newText = await showDialog<String>(
      context: context,
      builder: (_) => _EditCommentDialog(initialText: comment.commentText),
    );

    if (newText != null && newText.isNotEmpty) {
      await commentController.editComment(
        commentId: comment.id!,
        newText: newText,
      );
    }
  }
}

class _EditCommentDialog extends StatefulWidget {
  const _EditCommentDialog({required this.initialText});

  final String initialText;

  @override
  State<_EditCommentDialog> createState() => _EditCommentDialogState();
}

class _EditCommentDialogState extends State<_EditCommentDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialText);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    backgroundColor: const Color(0xFF1E293B),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
    title: Text(
      'Edit Comment',
      style: GoogleFonts.poppins(color: Colors.white, fontSize: 17),
    ),
    content: TextField(
      controller: _controller,
      autofocus: true,
      maxLines: 3,
      minLines: 1,
      style: GoogleFonts.poppins(color: Colors.white, fontSize: 14),
      decoration: InputDecoration(
        hintText: 'Edit your comment',
        hintStyle: const TextStyle(color: Colors.white70),
        filled: true,
        fillColor: Colors.white.withValues(alpha: 0.06),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel', style: TextStyle(color: Colors.white70)),
      ),
      TextButton(
        onPressed: () => Navigator.of(context).pop(_controller.text.trim()),
        child: const Text(
          'Save',
          style: TextStyle(
            color: Color(0xFF60A5FA),
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    ],
  );
}
