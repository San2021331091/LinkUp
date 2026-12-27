import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/services/linkup_api_service.dart';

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

  final LinkUpApiService _api = LinkUpApiService();

  bool get isChatConfigured =>
      SupabaseAuth.maybeClient != null && LinkUpApiService.isConfigured;
  bool get isSearchConfigured => isChatConfigured;
  bool get isVideoConfigured => isChatConfigured;
  bool get isImageConfigured =>
      SupabaseAuth.currentUserId.isNotEmpty && LinkUpApiService.isConfigured;

  Future<Map<String, dynamic>> _post(
    String path,
    Map<String, dynamic> body,
  ) async {
    try {
      return await _api.post(path, body);
    } on LinkUpApiException catch (error) {
      throw LinkUpAIException(error.message);
    }
  }

  Future<String> chat(List<Map<String, String>> messages) async {
    final result = await _post('/v1/ai/chat', {'messages': messages});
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
    final result = await _post('/v1/ai/search', {'query': cleanedQuery});
    final rawResults = result['results'];
    if (rawResults is! List) {
      throw const LinkUpAIException(
        'Web search returned an unreadable response.',
      );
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
      throw const LinkUpAIException(
        'AI could not format the title and description. Try again.',
      );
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
      throw const LinkUpAIException(
        'AI could not format the title and description. Try again.',
      );
    }
  }

  Future<MagicHourVideoProject> generateVideo(String prompt) async {
    final cleanedPrompt = prompt.trim();
    if (cleanedPrompt.length < 5 || cleanedPrompt.length > 2000) {
      throw const LinkUpAIException(
        'Describe the video in 5 to 2000 characters.',
      );
    }
    final result = await _post('/v1/ai/video', {
      'action': 'create',
      'prompt': cleanedPrompt,
    });
    return MagicHourVideoProject.fromJson(result);
  }

  Future<MagicHourVideoProject> getVideoStatus(String projectId) async {
    final result = await _post('/v1/ai/video', {
      'action': 'status',
      'project_id': projectId,
    });
    return MagicHourVideoProject.fromJson(result);
  }

  Future<File> downloadGeneratedVideo(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      throw const LinkUpAIException('LinkUp AI returned an invalid video URL.');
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
      throw const LinkUpAIException(
        'Could not download the generated video. Try again.',
      );
    }
  }

  Future<GeneratedAIImage> generateImage(String prompt) async {
    if (!isImageConfigured) {
      throw const LinkUpAIException('Sign in to generate an image.');
    }
    final cleanedPrompt = prompt.trim();
    if (cleanedPrompt.isEmpty || cleanedPrompt.length > 2048) {
      throw const LinkUpAIException(
        'The image prompt must be between 1 and 2048 characters.',
      );
    }

    return _imageFromApi('/v1/ai/image', {'prompt': cleanedPrompt});
  }

  /// Workers AI profile picture generator.
  Future<GeneratedAIImage> generateProfileImage(
    String description, {
    String style = 'clean digital portrait',
  }) async {
    if (!isImageConfigured) {
      throw const LinkUpAIException('Sign in to generate an image.');
    }
    final cleaned = description.trim();
    if (cleaned.isEmpty || cleaned.length > 500) {
      throw const LinkUpAIException(
        'Describe your profile image in 1 to 500 characters.',
      );
    }
    return _imageFromApi('/v1/ai/profile-image', {
      'prompt': cleaned,
      'style': style,
    });
  }

  Future<GeneratedAIImage> _imageFromApi(
    String path,
    Map<String, dynamic> body,
  ) async {
    try {
      final result = await _post(path, body);
      final imageBase64 = result['image'] ?? result['imageBase64'];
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
    } on FormatException {
      throw const LinkUpAIException('The generated image could not be read.');
    }
  }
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
  const GeneratedVideoMetadata({
    required this.title,
    required this.description,
  });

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
    this.silent = false,
  });

  final String id;
  final String status;
  final String? videoUrl;
  final String? error;
  final int? creditsCharged;

  /// True when the free fallback made the video without audio, so
  /// the chat can offer adding music in the editor.
  final bool silent;

  factory MagicHourVideoProject.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final status = json['status'];
    if (id is! String ||
        id.trim().isEmpty ||
        status is! String ||
        status.trim().isEmpty) {
      throw const LinkUpAIException(
        'LinkUp AI returned an invalid video project.',
      );
    }
    return MagicHourVideoProject(
      id: id,
      status: status,
      videoUrl: json['video_url'] is String
          ? json['video_url'] as String
          : null,
      error: json['error'] is String ? json['error'] as String : null,
      creditsCharged: json['credits_charged'] is int
          ? json['credits_charged'] as int
          : null,
      silent: json['silent'] == true,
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
