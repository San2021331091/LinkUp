import 'dart:io';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:uuid/uuid.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show FunctionException;
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/controller/video_feed_controller.dart';
import 'package:vibely/screens/home_screen.dart';
import 'package:vibely/services/account_moderation_service.dart';
import 'package:video_compress/video_compress.dart';
import 'package:dio/dio.dart' as dio;

class UploadController extends GetxController {
  RxBool isUploading = false.obs;
  RxDouble uploadProgress = 0.0.obs;

  final int maxVideoSizeMB = 50;

  final dio.Dio _dio = dio.Dio();

  /// COMPRESS VIDEO
  Future<File> compressVideoFile(String videoFilePath) async {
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

      final formData = dio.FormData.fromMap({
        "file": await dio.MultipartFile.fromFile(
          file.path,
          filename: "$videoId.mp4",
        ),
        "api_key": apiKey,
        "timestamp": timestamp,
        "public_id": publicId,
        "signature": signature,
      });

      final response = await _dio.post(
        "https://api.cloudinary.com/v1_1/$cloudName/video/upload",
        data: formData,
        options: dio.Options(contentType: "multipart/form-data"),
        onSendProgress: (sent, total) {
          if (total > 0) uploadProgress.value = 0.15 + 0.8 * sent / total;
        },
      );

      final secureUrl = response.data["secure_url"];

      if (secureUrl == null) {
        throw Exception("Cloudinary did not return secure_url");
      }

      return secureUrl as String;
    } on FunctionException catch (e) {
      throw Exception("Could not prepare upload: ${e.details}");
    } on dio.DioException catch (e) {
      throw Exception(
        "Cloudinary upload error: ${e.response?.data ?? e.message}",
      );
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

      final publishResult = await supabase.functions.invoke(
        'publish-video',
        body: {
          'video_id': videoId,
          'artist_song_name': artistSongName.trim(),
          'description_tags': descriptionTags.trim(),
          'video_url': videoUrl,
          'thumbnail_url': thumbnailUrl,
        },
      );
      if (publishResult.status < 200 || publishResult.status >= 300) {
        throw Exception('The video could not be published.');
      }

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
