import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:uuid/uuid.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show FunctionException;
import 'package:background_downloader/background_downloader.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/controller/video_feed_controller.dart';
import 'package:vibely/screens/home_screen.dart';
import 'package:vibely/services/account_moderation_service.dart';
import 'package:video_compress/video_compress.dart';

class UploadController extends GetxController {
  RxBool isUploading = false.obs;
  RxDouble uploadProgress = 0.0.obs;

  final int maxVideoSizeMB = 50;

  /// COMPRESS VIDEO
  Future<File> compressVideoFile(String videoFilePath) async {
    final progressSubscription = VideoCompress.compressProgress$.subscribe((
      progress,
    ) {
      if (!progress.isFinite) return;
      final compressionProgress = (progress.clamp(0, 100) / 100 * 0.15)
          .clamp(0.0, 0.15)
          .toDouble();
      uploadProgress.value = compressionProgress;
    });
    try {
      final compressedVideo = await VideoCompress.compressVideo(
        videoFilePath,
        quality: VideoQuality.MediumQuality,
        deleteOrigin: false,
      );

      if (compressedVideo == null || compressedVideo.file == null) {
        throw Exception("Video compression failed");
      }

      final file = compressedVideo.file!;
      if (await file.length() > maxVideoSizeMB * 1024 * 1024) {
        if (file.path != videoFilePath) await file.delete();
        throw Exception("Video too large (max $maxVideoSizeMB MB)");
      }

      return file;
    } catch (e) {
      throw Exception("Video compression error: $e");
    } finally {
      progressSubscription.unsubscribe();
    }
  }

  /// UPLOAD TO CLOUDINARY
  Future<String> uploadVideoToCloudinary({
    required File file,
    required String videoId,
  }) async {
    try {
      final signingResponse = await SupabaseAuth.supabase.functions.invoke(
        'sign-cloudinary-upload',
        body: {'public_id': videoId},
      );
      final signingData = Map<String, dynamic>.from(
        signingResponse.data as Map,
      );
      final apiKey = signingData['api_key'] as String;
      final cloudName = signingData['cloud_name'] as String;
      final timestamp = signingData['timestamp'].toString();
      final publicId = signingData['public_id'] as String;
      final signature = signingData['signature'] as String;

      final (baseDirectory, directory, filename) = await Task.split(
        filePath: file.path,
      );
      final uploadTask = UploadTask(
        url: "https://api.cloudinary.com/v1_1/$cloudName/video/upload",
        filename: filename,
        baseDirectory: baseDirectory,
        directory: directory,
        fields: {
          "api_key": apiKey,
          "timestamp": timestamp,
          "public_id": publicId,
          "signature": signature,
        },
        fileField: 'file',
        mimeType: 'video/mp4',
        displayName: 'LinkUp video',
        retries: 2,
        updates: Updates.statusAndProgress,
      );
      final result = await FileDownloader().upload(
        uploadTask,
        onProgress: (progress) {
          if (!progress.isFinite || progress < 0) return;
          uploadProgress.value =
              (0.15 + 0.8 * progress.clamp(0.0, 1.0)).toDouble();
        },
      );
      if (result.status != TaskStatus.complete) {
        final detail = result.responseBody?.trim();
        throw Exception(
          detail == null || detail.isEmpty
              ? result.exception?.description ?? 'The video transfer failed.'
              : detail,
        );
      }

      final responseData = result.responseBody == null
          ? null
          : jsonDecode(result.responseBody!);
      final secureUrl = responseData is Map
          ? responseData['secure_url']
          : null;
      if (secureUrl is! String || secureUrl.isEmpty) {
        throw Exception("Cloudinary did not return secure_url");
      }

      return secureUrl;
    } on FunctionException catch (e) {
      throw Exception("Could not prepare upload: ${e.details}");
    } catch (e) {
      throw Exception("Cloudinary upload error: $e");
    }
  }

  /// UPLOAD VIDEO + THUMBNAIL
  Future<Map<String, String>> uploadVideoWithThumbnail(
    String videoID,
    String videoFilePath,
  ) async {
    final compressed = await compressVideoFile(videoFilePath);
    uploadProgress.value = 0.15;
    try {
      final videoUrl = await uploadVideoToCloudinary(
        file: compressed,
        videoId: videoID,
      );
      final uri = Uri.parse(videoUrl);
      final thumbnailUrl = uri
          .replace(path: uri.path.replaceFirst(RegExp(r'\.[^/.]+$'), '.jpg'))
          .toString();
      return {'videoUrl': videoUrl, 'thumbnailUrl': thumbnailUrl};
    } finally {
      if (compressed.path != videoFilePath && await compressed.exists()) {
        await compressed.delete();
      }
    }
  }

  /// SAVE TO SUPABASE
  Future<bool> saveVideoInformationToSupabaseDatabase({
    required String artistSongName,
    String? audioTrackName,
    required String descriptionTags,
    required String videoFilePath,
    required BuildContext context,
  }) async {
    if (isUploading.value) return false;
    uploadProgress.value = 0;
    isUploading.value = true;

    try {
      final supabase = SupabaseAuth.supabase;
      final user = supabase.auth.currentUser;
      if (user == null) {
        throw Exception("User not logged in");
      }
      await AccountModerationService.ensureCurrentUserCanPost();

      const uuid = Uuid();
      final videoId = uuid.v4();

      final result = await uploadVideoWithThumbnail(videoId, videoFilePath);

      final videoUrl = result["videoUrl"];
      final thumbnailUrl = result["thumbnailUrl"];

      uploadProgress.value = 0.97;
      final publishResult = await supabase.functions.invoke(
        'publish-video',
        body: {
          'video_id': videoId,
          'artist_song_name': artistSongName.trim(),
          'audio_track_name': audioTrackName?.trim(),
          'description_tags': descriptionTags.trim(),
          'video_url': videoUrl,
          'thumbnail_url': thumbnailUrl,
        },
      );
      if (publishResult.status < 200 || publishResult.status >= 300) {
        throw Exception('The video could not be published.');
      }
      uploadProgress.value = 0.99;

      if (Get.isRegistered<VideoFeedController>()) {
        await Get.find<VideoFeedController>().fetchVideos(
          forceRefresh: true,
          prioritizeVideoId: videoId,
        );
      }

      // The Edge Function verifies the signed-in uploader and fans out the
      // FCM notification. Keep a successful reel upload successful if push
      // delivery is temporarily unavailable.
      try {
        await supabase.functions.invoke(
          'notify-new-reel',
          body: {'video_id': videoId},
        );
      } catch (e) {
        debugPrint('New reel notification could not be sent: $e');
      }

      uploadProgress.value = 1;

      Get.snackbar(
        "Success",
        "Video Uploaded Successfully",
        snackPosition: SnackPosition.TOP,
        backgroundColor: Colors.green.shade600,
        colorText: Colors.white,
        duration: const Duration(seconds: 3),
      );

      Get.offAll(() => const HomeScreen());
      return true;
    } catch (e) {
      Get.snackbar(
        "Upload Failed",
        e is FunctionException
            ? 'Could not publish video: ${e.details}'
            : e.toString(),
        snackPosition: SnackPosition.TOP,
        backgroundColor: Colors.red.shade600,
        colorText: Colors.white,
        duration: const Duration(seconds: 6),
      );
      return false;
    } finally {
      isUploading.value = false;
    }
  }
}
