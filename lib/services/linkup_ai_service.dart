import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show FunctionException;
import 'package:vibely/authentication/supabase_auth.dart';

class LinkUpAIService {
  LinkUpAIService()
    : _dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 20),
          receiveTimeout: const Duration(minutes: 2),
          sendTimeout: const Duration(seconds: 30),
        ),
      );

  final Dio _dio;

  bool get isChatConfigured => SupabaseAuth.maybeClient != null;
  bool get isSearchConfigured => isChatConfigured;
  bool get isVideoConfigured => isChatConfigured;
  bool get isImageConfigured => SupabaseAuth.currentUserId.isNotEmpty;

  Future<Map<String, dynamic>> _invoke(
    String functionName,
    Map<String, dynamic> body,
  ) async {
    final client = SupabaseAuth.maybeClient;
    if (client == null) throw const LinkUpAIException('Sign in to use LinkUp AI.');
    try {
      final response = await client.functions.invoke(functionName, body: body);
      if (response.data is Map) {
        return Map<String, dynamic>.from(response.data as Map);
      }
      throw const LinkUpAIException('LinkUp AI returned an unreadable response.');
    } on FunctionException catch (error) {
      throw LinkUpAIException(_functionError(error));
    }
  }

  Future<String> chat(List<Map<String, String>> messages) async {
    final result = await _invoke('linkup-ai', {
      'action': 'chat',
      'messages': messages,
    });
    final reply = result['reply'];
    if (reply is! String || reply.trim().isEmpty) {
      throw const LinkUpAIException('LinkUp AI returned an empty response.');
    }
    return reply.trim();
  }

  Future<List<TavilySearchResult>> searchWeb(String query) async {
    final cleanedQuery = query.trim();
    if (cleanedQuery.isEmpty || cleanedQuery.length > 400) {
      throw const LinkUpAIException(
        'The web search query must be between 1 and 400 characters.',
      );
    }
    final result = await _invoke('linkup-ai', {
      'action': 'search',
      'query': cleanedQuery,
    });
    final rawResults = result['results'];
    if (rawResults is! List) {
      throw const LinkUpAIException('Web search returned an unreadable response.');
    }
    final results = rawResults
        .whereType<Map>()
        .map(TavilySearchResult.fromJson)
        .where((item) => item.url.isNotEmpty)
        .toList(growable: false);
    if (results.isEmpty) {
      throw const LinkUpAIException(
        'No useful web results were found. Try a different search.',
      );
    }
    return results;
  }

  Future<GeneratedVideoMetadata> generateVideoMetadata(String clipNotes) async {
    final notes = clipNotes.trim();
    if (notes.isEmpty || notes.length > 1500) {
      throw const LinkUpAIException(
        'Describe your clip in 1 to 1500 characters first.',
      );
    }
    final reply = await chat([
      {
        'role': 'user',
        'content':
            'Write a LinkUp video post title and description for this clip. '
            'Return only valid JSON with string fields "title" and "description". '
            'Keep the title under 90 characters. Make the description natural, '
            'specific to the notes, and at most 400 characters; add up to three '
            'relevant hashtags at the end. Do not invent facts. Clip notes: $notes',
      },
    ]);
    final jsonStart = reply.indexOf('{');
    final jsonEnd = reply.lastIndexOf('}');
    if (jsonStart < 0 || jsonEnd <= jsonStart) {
      throw const LinkUpAIException('AI could not format the title and description. Try again.');
    }
    try {
      final decoded = jsonDecode(reply.substring(jsonStart, jsonEnd + 1));
      if (decoded is! Map ||
          decoded['title'] is! String ||
          decoded['description'] is! String) {
        throw const FormatException();
      }
      final title = (decoded['title'] as String).trim();
      final description = (decoded['description'] as String).trim();
      if (title.isEmpty || description.isEmpty) throw const FormatException();
      return GeneratedVideoMetadata(title: title, description: description);
    } on FormatException {
      throw const LinkUpAIException('AI could not format the title and description. Try again.');
    }
  }

  Future<MagicHourVideoProject> generateVideo(String prompt) async {
    final cleanedPrompt = prompt.trim();
    if (cleanedPrompt.length < 5 || cleanedPrompt.length > 2000) {
      throw const LinkUpAIException(
        'Describe the video in 5 to 2000 characters.',
      );
    }
    final result = await _invoke('generate-linkup-video', {
      'action': 'create',
      'prompt': cleanedPrompt,
    });
    return MagicHourVideoProject.fromJson(result);
  }

  Future<MagicHourVideoProject> getVideoStatus(String projectId) async {
    final result = await _invoke('generate-linkup-video', {
      'action': 'status',
      'project_id': projectId,
    });
    return MagicHourVideoProject.fromJson(result);
  }

  Future<File> downloadGeneratedVideo(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      throw const LinkUpAIException('Magic Hour returned an invalid video URL.');
    }
    final file = File(
      '${Directory.systemTemp.path}${Platform.pathSeparator}'
      'linkup_ai_${DateTime.now().microsecondsSinceEpoch}.mp4',
    );
    try {
      await _dio.download(url, file.path);
      return file;
    } catch (_) {
      if (await file.exists()) await file.delete();
      throw const LinkUpAIException('Could not download the generated video. Try again.');
    }
  }

  Future<GeneratedAIImage> generateImage(String prompt) async {
    final client = SupabaseAuth.maybeClient;
    if (client == null || !isImageConfigured) {
      throw const LinkUpAIException('Sign in to generate an image.');
    }
    final cleanedPrompt = prompt.trim();
    if (cleanedPrompt.isEmpty || cleanedPrompt.length > 2048) {
      throw const LinkUpAIException(
        'The image prompt must be between 1 and 2048 characters.',
      );
    }

    try {
      final response = await client.functions.invoke(
        'generate-linkup-image',
        body: {'prompt': cleanedPrompt},
      );
      final body = _decodeCloudflareResponse(response.data);
      if (body is GeneratedAIImage) return body;
      final result = body is Map && body['result'] is Map
          ? body['result'] as Map
          : body;
      final imageBase64 = result is Map
          ? (result['image'] ?? result['imageBase64'])
          : null;
      if (imageBase64 is! String || imageBase64.isEmpty) {
        throw const LinkUpAIException('The image generator returned no image.');
      }

      final dataUriMatch = RegExp(
        r'^data:(image/[^;,]+);base64,',
        caseSensitive: false,
      ).firstMatch(imageBase64);
      final encodedImage = dataUriMatch == null
          ? imageBase64
          : imageBase64.substring(dataUriMatch.end);
      return GeneratedAIImage(
        bytes: base64Decode(encodedImage),
        mimeType: dataUriMatch?.group(1) ?? 'image/jpeg',
      );
    } on FunctionException catch (error) {
      throw LinkUpAIException(_functionError(error, fallback: 'Image generation failed.'));
    } on FormatException {
      throw const LinkUpAIException('The generated image could not be read.');
    }
  }

  dynamic _decodeCloudflareResponse(dynamic data) {
    if (data is List<int>) {
      final bytes = Uint8List.fromList(data);
      if (_looksLikeJpeg(bytes)) {
        return GeneratedAIImage(bytes: bytes, mimeType: 'image/jpeg');
      }
      if (_looksLikePng(bytes)) {
        return GeneratedAIImage(bytes: bytes, mimeType: 'image/png');
      }
      return jsonDecode(utf8.decode(bytes));
    }
    return data;
  }

  String _functionError(FunctionException error, {String? fallback}) {
    final details = error.details;
    if (details is Map && details['error'] is String) {
      return details['error'] as String;
    }
    if (details is String && details.trim().isNotEmpty) return details;
    if (error.status == 401 || error.status == 403) {
      return 'Sign in again to use LinkUp AI.';
    }
    if (error.status == 429) return 'Too many requests. Try again shortly.';
    return fallback ?? 'LinkUp AI is unavailable right now. Please try again.';
  }

  bool _looksLikeJpeg(Uint8List bytes) =>
      bytes.length >= 3 &&
      bytes[0] == 0xff &&
      bytes[1] == 0xd8 &&
      bytes[2] == 0xff;

  bool _looksLikePng(Uint8List bytes) =>
      bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4e &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0d &&
      bytes[5] == 0x0a &&
      bytes[6] == 0x1a &&
      bytes[7] == 0x0a;
}

class TavilySearchResult {
  const TavilySearchResult({
    required this.title,
    required this.url,
    required this.content,
  });

  final String title;
  final String url;
  final String content;

  factory TavilySearchResult.fromJson(Map<dynamic, dynamic> json) {
    final title = json['title'];
    final url = json['url'];
    final content = json['content'];
    return TavilySearchResult(
      title: title is String && title.trim().isNotEmpty
          ? title.trim()
          : 'Web result',
      url: url is String ? url.trim() : '',
      content: content is String ? content.trim() : '',
    );
  }
}

class GeneratedVideoMetadata {
  const GeneratedVideoMetadata({required this.title, required this.description});

  final String title;
  final String description;
}

class MagicHourVideoProject {
  const MagicHourVideoProject({
    required this.id,
    required this.status,
    this.videoUrl,
    this.error,
    this.creditsCharged,
  });

  final String id;
  final String status;
  final String? videoUrl;
  final String? error;
  final int? creditsCharged;

  factory MagicHourVideoProject.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final status = json['status'];
    if (id is! String || id.trim().isEmpty ||
        status is! String || status.trim().isEmpty) {
      throw const LinkUpAIException('Magic Hour returned an invalid project.');
    }
    return MagicHourVideoProject(
      id: id,
      status: status,
      videoUrl: json['video_url'] is String ? json['video_url'] as String : null,
      error: json['error'] is String ? json['error'] as String : null,
      creditsCharged: json['credits_charged'] is int
          ? json['credits_charged'] as int
          : null,
    );
  }
}

class GeneratedAIImage {
  const GeneratedAIImage({required this.bytes, required this.mimeType});

  final Uint8List bytes;
  final String mimeType;

  String get fileExtension => mimeType == 'image/png' ? 'png' : 'jpg';
}

class LinkUpAIException implements Exception {
  const LinkUpAIException(this.message);

  final String message;

  @override
  String toString() => message;
}
