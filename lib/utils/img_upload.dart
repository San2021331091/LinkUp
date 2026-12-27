import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';

/// Uploads in-memory image bytes (e.g. an AI-generated profile picture)
/// and returns the hosted URL, or null on failure.
Future<String?> uploadImageBytesToImgBB(List<int> bytes) async {
  try {
    final dio = Dio();
    final apiKey = dotenv.env['IMG_BB_API_KEY'];
    if (apiKey == null || apiKey.isEmpty) return null;
    final response = await dio.post(
      'https://api.imgbb.com/1/upload',
      queryParameters: {'key': apiKey},
      data: FormData.fromMap({'image': base64Encode(bytes)}),
    );
    if (response.statusCode == 200) {
      return response.data['data']['url'] as String?;
    }
    debugPrint('ImgBB upload failed: ${response.data}');
    return null;
  } catch (e) {
    debugPrint('ImgBB upload error: $e');
    return null;
  }
}

Future<String?> uploadImageToImgBB(File imageFile) async {
  try {
    final dio = Dio();
    final apiKey = dotenv.env['IMG_BB_API_KEY'];
    if (apiKey == null) throw Exception("IMG_BB_API_KEY not found in .env");

    final bytes = await imageFile.readAsBytes();
    final base64Image = base64Encode(bytes);

    final response = await dio.post(
      'https://api.imgbb.com/1/upload',
      queryParameters: {'key': apiKey},
      data: FormData.fromMap({'image': base64Image}),
    );

    if (response.statusCode == 200) {
      final data = response.data['data'];
      return data['url'] as String;
    } else {
      debugPrint("ImgBB upload failed: ${response.data}");
      return null;
    }
  } catch (e) {
    debugPrint("ImgBB upload error: $e");
    return null;
  }
}
