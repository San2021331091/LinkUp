import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';

class LinkUpAIService {
  LinkUpAIService()
    : _dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 20),
          receiveTimeout: const Duration(minutes: 2),
          sendTimeout: const Duration(seconds: 30),
        ),
      );

  static const _openRouterUrl = 'https://openrouter.ai/api/v1/chat/completions';
  static const _tavilySearchUrl = 'https://api.tavily.com/search';
  static const _cloudflareModel = '@cf/black-forest-labs/flux-1-schnell';

  final Dio _dio;

  String? _setting(String key) {
    if (!dotenv.isInitialized) return null;
    final value = dotenv.env[key]?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  String? get _openRouterApiKey => _setting('OPENROUTER_API_KEY');
  String? get _tavilyApiKey => _setting('TAVILY_API_KEY');
  String? get _cloudflareAccountId => _setting('CLOUDFLARE_ACCOUNT_ID');
  String? get _cloudflareApiToken => _setting('CLOUDFLARE_API_TOKEN');

  String get _openRouterModel =>
      _setting('OPENROUTER_MODEL') ?? 'deepseek/deepseek-v4.1-flash-1017';

  bool get isChatConfigured => _openRouterApiKey != null;

  bool get isSearchConfigured => _tavilyApiKey != null;

  bool get isImageConfigured =>
      _cloudflareAccountId != null && _cloudflareApiToken != null;

  Future<String> chat(List<Map<String, String>> messages) async {
    final apiKey = _openRouterApiKey;
    if (apiKey == null) {
      throw const LinkUpAIException(
        'OPENROUTER_API_KEY is missing from the app .env file.',
      );
    }

    try {
      final response = await _dio.post<Map<String, dynamic>>(
        _openRouterUrl,
        data: {
          'model': _openRouterModel,
          'messages': [
            {
              'role': 'system',
              'content':
                  'You are LinkUp AI, a helpful assistant inside the LinkUp social app. Answer clearly and accurately. Use concise Markdown with descriptive headings for longer answers, short paragraphs, useful bullet or numbered lists, and fenced code blocks with a language tag. Use tables only when they make comparisons easier. Keep simple answers brief. When web search results are provided, base current factual claims on those results, cite the supplied URLs as Markdown links, and say when the sources do not establish an answer.',
            },
            ...messages,
          ],
          'max_tokens': 1200,
          'temperature': 0.7,
        },
        options: Options(
          contentType: Headers.jsonContentType,
          responseType: ResponseType.json,
          headers: {'Authorization': 'Bearer $apiKey', 'X-Title': 'LinkUp AI'},
        ),
      );

      final choices = response.data?['choices'];
      final firstChoice = choices is List && choices.isNotEmpty
          ? choices.first
          : null;
      final message = firstChoice is Map ? firstChoice['message'] : null;
      final reply = message is Map ? _messageText(message['content']) : null;
      if (reply == null || reply.trim().isEmpty) {
        throw const LinkUpAIException('The AI returned an empty response.');
      }
      return reply.trim();
    } on DioException catch (error) {
      throw _toAIException(error);
    }
  }

  Future<List<TavilySearchResult>> searchWeb(String query) async {
    final apiKey = _tavilyApiKey;
    if (apiKey == null) {
      throw const LinkUpAIException(
        'TAVILY_API_KEY is missing from the app .env file.',
      );
    }
    final cleanedQuery = query.trim();
    if (cleanedQuery.isEmpty || cleanedQuery.length > 400) {
      throw const LinkUpAIException(
        'The web search query must be between 1 and 400 characters.',
      );
    }

    try {
      final response = await _dio.post<Map<String, dynamic>>(
        _tavilySearchUrl,
        data: {
          'query': cleanedQuery,
          'search_depth': 'basic',
          'topic': 'general',
          'max_results': 5,
          'include_answer': false,
          'include_raw_content': false,
          'include_favicon': false,
        },
        options: Options(
          contentType: Headers.jsonContentType,
          responseType: ResponseType.json,
          headers: {'Authorization': 'Bearer $apiKey'},
        ),
      );

      final rawResults = response.data?['results'];
      if (rawResults is! List) {
        throw const LinkUpAIException(
          'Tavily returned an unreadable search response.',
        );
      }
      final results = rawResults
          .whereType<Map>()
          .map(TavilySearchResult.fromJson)
          .where((result) {
            final uri = Uri.tryParse(result.url);
            return uri != null &&
                uri.host.isNotEmpty &&
                (uri.scheme == 'https' || uri.scheme == 'http');
          })
          .toList(growable: false);
      if (results.isEmpty) {
        throw const LinkUpAIException(
          'Tavily did not find any useful results. Try a different query.',
        );
      }
      return results;
    } on DioException catch (error) {
      throw _toAIException(error);
    }
  }

  Future<GeneratedAIImage> generateImage(String prompt) async {
    final accountId = _cloudflareAccountId;
    final apiToken = _cloudflareApiToken;
    if (accountId == null || apiToken == null) {
      throw const LinkUpAIException(
        'CLOUDFLARE_ACCOUNT_ID and CLOUDFLARE_API_TOKEN are required in the app .env file.',
      );
    }
    final cleanedPrompt = prompt.trim();
    if (cleanedPrompt.isEmpty || cleanedPrompt.length > 2048) {
      throw const LinkUpAIException(
        'The image prompt must be between 1 and 2048 characters.',
      );
    }

    final endpoint = Uri.parse(
      'https://api.cloudflare.com/client/v4/accounts/'
      '${Uri.encodeComponent(accountId)}/ai/run/$_cloudflareModel',
    );

    try {
      final response = await _dio.post<dynamic>(
        endpoint.toString(),
        data: {'prompt': cleanedPrompt},
        options: Options(
          contentType: Headers.jsonContentType,
          responseType: ResponseType.bytes,
          headers: {'Authorization': 'Bearer $apiToken'},
        ),
      );

      final contentType = response.headers
          .value(Headers.contentTypeHeader)
          ?.split(';')
          .first
          .trim()
          .toLowerCase();
      final responseBytes = response.data;
      if (responseBytes is List<int> &&
          contentType != null &&
          contentType.startsWith('image/')) {
        return GeneratedAIImage(
          bytes: Uint8List.fromList(responseBytes),
          mimeType: contentType,
        );
      }

      final body = _decodeCloudflareResponse(responseBytes);
      if (body is GeneratedAIImage) return body;
      final result = body is Map && body['result'] is Map
          ? body['result'] as Map
          : body;
      final imageBase64 = result is Map
          ? (result['image'] ?? result['imageBase64'])
          : null;
      if (imageBase64 is! String || imageBase64.isEmpty) {
        throw const LinkUpAIException(
          'Cloudflare did not return a generated image.',
        );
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
    } on DioException catch (error) {
      throw _toAIException(error);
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

  String? _messageText(dynamic content) {
    if (content is String) return content;
    if (content is List) {
      return content
          .whereType<Map>()
          .map((part) => part['text'])
          .whereType<String>()
          .join();
    }
    return null;
  }

  LinkUpAIException _toAIException(DioException error) {
    dynamic data = error.response?.data;
    if (data is List<int>) {
      try {
        data = jsonDecode(utf8.decode(data));
      } on FormatException {
        data = null;
      }
    }
    if (data is Map) {
      final providerError = data['error'];
      if (providerError is String) return LinkUpAIException(providerError);
      if (providerError is Map && providerError['message'] is String) {
        return LinkUpAIException(providerError['message'] as String);
      }
      final errors = data['errors'];
      if (errors is List && errors.isNotEmpty && errors.first is Map) {
        final message = (errors.first as Map)['message'];
        if (message is String) return LinkUpAIException(message);
      }
      final detail = data['detail'];
      if (detail is Map && detail['error'] is String) {
        return LinkUpAIException(detail['error'] as String);
      }
      if (detail is String) return LinkUpAIException(detail);
    }
    if (error.response?.statusCode == 401 ||
        error.response?.statusCode == 403) {
      return const LinkUpAIException(
        'The AI provider rejected its API credentials. Check the provider keys in .env.',
      );
    }
    if (error.response?.statusCode == 429) {
      return const LinkUpAIException(
        'Too many requests. Please try again shortly.',
      );
    }
    return const LinkUpAIException(
      'AI is unavailable right now. Please try again.',
    );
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
