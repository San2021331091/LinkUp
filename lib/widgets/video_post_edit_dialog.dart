import 'dart:io';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';

class VideoPostEditResult {
  const VideoPostEditResult({
    required this.title,
    required this.description,
    required this.audioTrackName,
    required this.createdAt,
    this.replacementVideoPath,
  });

  final String title;
  final String description;
  final String audioTrackName;
  final DateTime createdAt;

  /// Local path of a newly picked video that replaces the old file,
  /// Facebook-style. Null keeps the current video.
  final String? replacementVideoPath;
}

/// Facebook-style edit post sheet: everything can be set again —
/// video file, title, description, audio name and post date.
class VideoPostEditDialog extends StatefulWidget {
  const VideoPostEditDialog({
    required this.title,
    required this.description,
    required this.createdAt,
    this.audioTrackName = '',
    this.thumbnailUrl,
    super.key,
  });

  final String title;
  final String description;
  final String audioTrackName;
  final String? thumbnailUrl;
  final DateTime createdAt;

  @override
  State<VideoPostEditDialog> createState() => _VideoPostEditDialogState();
}

class _VideoPostEditDialogState extends State<VideoPostEditDialog> {
  late final TextEditingController _titleController;
  late final TextEditingController _descriptionController;
  late final TextEditingController _audioController;
  late DateTime _createdAt;
  String? _replacementVideoPath;

  @override
  void initState() {
    super.initState();
    _titleController = TextEditingController(text: widget.title);
    _descriptionController = TextEditingController(text: widget.description);
    _audioController = TextEditingController(text: widget.audioTrackName);
    _createdAt = widget.createdAt;
  }

  @override
  void dispose() {
    _titleController.dispose();
    _descriptionController.dispose();
    _audioController.dispose();
    super.dispose();
  }

  Future<void> _pickReplacementVideo() async {
    final picked = await ImagePicker().pickVideo(
      source: ImageSource.gallery,
    );
    if (picked == null || !mounted) return;
    setState(() => _replacementVideoPath = picked.path);
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _createdAt,
      firstDate: DateTime(2000),
      lastDate: DateTime.now().add(const Duration(days: 3650)),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _createdAt = DateTime(
        picked.year,
        picked.month,
        picked.day,
        _createdAt.hour,
        _createdAt.minute,
      );
    });
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_createdAt),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _createdAt = DateTime(
        _createdAt.year,
        _createdAt.month,
        _createdAt.day,
        picked.hour,
        picked.minute,
      );
    });
  }

  InputDecoration _field(String label, {String? hint, IconData? icon}) {
    return InputDecoration(
      labelText: label,
      hintText: hint,
      prefixIcon: icon == null ? null : Icon(icon, color: Colors.white70),
      labelStyle: const TextStyle(color: Colors.white70),
      hintStyle: const TextStyle(color: Colors.white38),
      filled: true,
      fillColor: Colors.white.withValues(alpha: 0.07),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: Color(0xFF3B82F6)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final audioName = _audioController.text.trim();
    return AlertDialog(
      backgroundColor: const Color(0xFF0B1B3A),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      title: Text(
        'Edit post',
        style: GoogleFonts.poppins(
          color: Colors.white,
          fontSize: 19,
          fontWeight: FontWeight.w800,
        ),
      ),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Current / replacement video, Facebook-style.
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (_replacementVideoPath != null)
                        const ColoredBox(
                          color: Color(0xFF122A52),
                          child: Icon(
                            Icons.movie_rounded,
                            color: Colors.white70,
                            size: 52,
                          ),
                        )
                      else if ((widget.thumbnailUrl ?? '').startsWith('http'))
                        Image.network(
                          widget.thumbnailUrl!,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => const ColoredBox(
                            color: Color(0xFF122A52),
                            child: Icon(
                              Icons.movie_rounded,
                              color: Colors.white70,
                              size: 52,
                            ),
                          ),
                        )
                      else
                        const ColoredBox(
                          color: Color(0xFF122A52),
                          child: Icon(
                            Icons.movie_rounded,
                            color: Colors.white70,
                            size: 52,
                          ),
                        ),
                      if (audioName.isNotEmpty)
                        Positioned(
                          left: 10,
                          bottom: 10,
                          child: Container(
                            constraints: const BoxConstraints(maxWidth: 260),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.72),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.18),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.music_note_rounded,
                                  color: Colors.white,
                                  size: 15,
                                ),
                                const SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    audioName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: GoogleFonts.poppins(
                                      color: Colors.white,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: _pickReplacementVideo,
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: BorderSide(
                    color: Colors.white.withValues(alpha: 0.3),
                  ),
                  padding: const EdgeInsets.symmetric(vertical: 13),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                icon: const Icon(Icons.upload_rounded),
                label: Text(
                  _replacementVideoPath == null
                      ? 'Replace video (upload new)'
                      : 'New video selected — tap to change',
                ),
              ),
              if (_replacementVideoPath != null) ...[
                const SizedBox(height: 6),
                Text(
                  File(_replacementVideoPath!).uri.pathSegments.last,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white54, fontSize: 11),
                ),
                TextButton(
                  onPressed: () =>
                      setState(() => _replacementVideoPath = null),
                  child: const Text('Keep current video instead'),
                ),
              ],
              const SizedBox(height: 14),
              TextField(
                controller: _titleController,
                maxLength: 120,
                style: const TextStyle(color: Colors.white),
                decoration: _field(
                  'Title',
                  icon: Icons.movie_creation_outlined,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _descriptionController,
                minLines: 2,
                maxLines: 5,
                maxLength: 2000,
                style: const TextStyle(color: Colors.white),
                decoration: _field(
                  'Description and tags',
                  hint: 'Write about this video… #tags',
                  icon: Icons.notes_rounded,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _audioController,
                maxLength: 160,
                onChanged: (_) => setState(() {}),
                style: const TextStyle(color: Colors.white),
                decoration: _field(
                  'Audio name',
                  hint: 'Song name · Artist (shows in black box)',
                  icon: Icons.music_note_rounded,
                ),
              ),
              const SizedBox(height: 12),
              const Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Post date and time',
                  style: TextStyle(
                    color: Colors.white70,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                      ),
                      icon: const Icon(Icons.calendar_month_outlined),
                      label: Text(
                        MaterialLocalizations.of(
                          context,
                        ).formatMediumDate(_createdAt),
                        overflow: TextOverflow.ellipsis,
                      ),
                      onPressed: _pickDate,
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                    ),
                    icon: const Icon(Icons.schedule_rounded),
                    label: Text(
                      MaterialLocalizations.of(
                        context,
                      ).formatTimeOfDay(TimeOfDay.fromDateTime(_createdAt)),
                    ),
                    onPressed: _pickTime,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF2563EB),
          ),
          onPressed: () => Navigator.of(context).pop(
            VideoPostEditResult(
              title: _titleController.text.trim(),
              description: _descriptionController.text.trim(),
              audioTrackName: _audioController.text.trim(),
              createdAt: _createdAt,
              replacementVideoPath: _replacementVideoPath,
            ),
          ),
          child: const Text('Save'),
        ),
      ],
    );
  }
}
