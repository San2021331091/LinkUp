import 'dart:io';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:vibely/screens/google_flow_screen.dart';
import 'package:vibely/screens/upload_form.dart';
import 'package:vibely/services/device_video_picker.dart';

class UploadVideoScreen extends StatefulWidget {
  const UploadVideoScreen({super.key});

  @override
  State<UploadVideoScreen> createState() => _UploadVideoScreenState();
}

class _UploadVideoScreenState extends State<UploadVideoScreen> {
  Future<void> _chooseVideo(ImageSource source) async {
    final video = await ImagePicker().pickVideo(source: source);
    if (video == null || !mounted) return;
    await Get.to(
      () => UploadForm(videoFile: File(video.path), videoPath: video.path),
    );
  }

  Future<void> _chooseFromStorage() async {
    try {
      final video = await DeviceVideoPicker().pickFromStorage();
      if (video == null || !mounted) return;
      await Get.to(
        () => UploadForm(videoFile: video, videoPath: video.path),
      );
    } catch (error) {
      if (mounted) {
        Get.snackbar(
          'Could not open storage',
          error.toString(),
          snackPosition: SnackPosition.BOTTOM,
        );
      }
    }
  }

  Future<void> _openGoogleFlow() async {
    await Get.to(() => const GoogleFlowScreen());
  }

  Widget _actionButton({
    required IconData icon,
    required String label,
    required VoidCallback onPressed,
    bool primary = false,
  }) {
    return SizedBox(
      height: 54,
      child: primary
          ? FilledButton.icon(
              onPressed: onPressed,
              icon: Icon(icon),
              label: Text(label),
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF4F7DFF),
                foregroundColor: Colors.white,
                textStyle: GoogleFonts.poppins(fontWeight: FontWeight.w600),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
            )
          : OutlinedButton.icon(
              onPressed: onPressed,
              icon: Icon(icon),
              label: Text(label),
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.white,
                side: BorderSide(color: Colors.white.withValues(alpha: 0.16)),
                textStyle: GoogleFonts.poppins(fontWeight: FontWeight.w500),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF001527),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Share a video',
                style: GoogleFonts.poppins(
                  color: Colors.white,
                  fontSize: 28,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Choose a clip and add the details your community will see.',
                style: GoogleFonts.poppins(
                  color: const Color(0xFFBAC7DF),
                  fontSize: 14,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 26),
              Container(
                padding: const EdgeInsets.all(22),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFF243D78), Color(0xFF17264A)],
                  ),
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      height: 58,
                      width: 58,
                      decoration: BoxDecoration(
                        color: const Color(0xFF4F7DFF).withValues(alpha: 0.22),
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: const Icon(
                        Icons.video_collection_rounded,
                        color: Color(0xFFBBD1FF),
                        size: 30,
                      ),
                    ),
                    const SizedBox(height: 18),
                    Text(
                      'Ready to post?',
                      style: GoogleFonts.poppins(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      'Upload a video from your device or record a new one.',
                      style: GoogleFonts.poppins(
                        color: const Color(0xFFD0DAEE),
                        fontSize: 13,
                        height: 1.5,
                      ),
                    ),
                    const SizedBox(height: 18),
                    _actionButton(
                      icon: Icons.folder_open_rounded,
                      label: 'Browse device storage',
                      onPressed: _chooseFromStorage,
                      primary: true,
                    ),
                    const SizedBox(height: 10),
                    _actionButton(
                      icon: Icons.video_library_outlined,
                      label: 'Choose from gallery',
                      onPressed: () => _chooseVideo(ImageSource.gallery),
                    ),
                    const SizedBox(height: 10),
                    _actionButton(
                      icon: Icons.videocam_outlined,
                      label: 'Record video',
                      onPressed: () => _chooseVideo(ImageSource.camera),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: const Color(0xFF101B33),
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(color: Colors.white.withValues(alpha: 0.09)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.auto_awesome_rounded,
                          color: Color(0xFFB49BFF),
                          size: 22,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Made a video in Google Flow?',
                            style: GoogleFonts.poppins(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Open Flow inside LinkUp. When you download a video, it is saved to Downloads and opens in the upload form.',
                      style: GoogleFonts.poppins(
                        color: const Color(0xFFBAC7DF),
                        fontSize: 12,
                        height: 1.55,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: _actionButton(
                            icon: Icons.movie_creation_outlined,
                            label: 'Open Flow in LinkUp',
                            onPressed: _openGoogleFlow,
                            primary: true,
                          ),
                        ),
                        const SizedBox(width: 10),
                        IconButton.outlined(
                          tooltip: 'Choose a downloaded Flow video',
                          onPressed: _chooseFromStorage,
                          style: IconButton.styleFrom(
                            foregroundColor: Colors.white,
                            side: BorderSide(
                              color: Colors.white.withValues(alpha: 0.16),
                            ),
                            fixedSize: const Size(54, 54),
                          ),
                          icon: const Icon(Icons.folder_open_rounded),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
