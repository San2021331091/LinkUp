import 'package:dio/dio.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:vibely/authentication/supabase_auth.dart';

/// Client for the LinkUp Hono REST API on Cloudflare Workers
/// (E:\LinkUp\api), which replaced the Supabase Edge Functions.
///
/// Set LINKUP_API_URL in the app config, e.g.
///   LINKUP_API_URL=https://linkup-api.<account>.workers.dev
/// Only that public URL belongs in the app; all secrets live on the
/// Worker. Requests carry the Supabase access token, which the API
/// verifies and uses for row-level security.
class LinkUpApiService {
  LinkUpApiService()
    : _dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 20),
          receiveTimeout: const Duration(minutes: 2),
          sendTimeout: const Duration(seconds: 30),
        ),
      );

  final Dio _dio;

  // Deployed Worker; LINKUP_API_URL in config overrides it.
  static const defaultBaseUrl = 'https://linkup-api.temple-run.workers.dev';

  static String get baseUrl {
    final raw = dotenv.isInitialized
        ? dotenv.env['LINKUP_API_URL']?.trim()
        : null;
    final url = (raw == null || raw.isEmpty) ? defaultBaseUrl : raw;
    return url.endsWith('/') ? url.substring(0, url.length - 1) : url;
  }

  static bool get isConfigured => true;

  /// wss:// URL for live-stream signaling (Durable Object in the Worker).
  static Uri signalingUri(String liveStreamId, String role) {
    final httpUri = Uri.parse(baseUrl);
    return httpUri.replace(
      scheme: httpUri.scheme == 'https' ? 'wss' : 'ws',
      path: '/v1/live-streams/$liveStreamId/signaling',
      queryParameters: {'role': role},
    );
  }

  Future<Map<String, String>> _headers() async {
    final token = SupabaseAuth.maybeClient?.auth.currentSession?.accessToken;
    if (token == null || token.isEmpty) {
      throw const LinkUpApiException('Sign in to continue.', statusCode: 401);
    }
    return {'Authorization': 'Bearer $token'};
  }

  String _url(String path) => '$baseUrl$path';

  Future<Map<String, dynamic>> post(
    String path,
    Map<String, dynamic> body,
  ) async {
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        _url(path),
        data: body,
        options: Options(headers: await _headers()),
      );
      return response.data ?? <String, dynamic>{};
    } on DioException catch (error) {
      throw LinkUpApiException.fromDio(error);
    }
  }

  Future<Map<String, dynamic>> get(
    String path, {
    Map<String, dynamic>? queryParameters,
    Duration? timeout,
  }) async {
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        _url(path),
        queryParameters: queryParameters,
        options: Options(
          headers: await _headers(),
          connectTimeout: timeout,
          sendTimeout: timeout,
          receiveTimeout: timeout,
        ),
      );
      return response.data ?? <String, dynamic>{};
    } on DioException catch (error) {
      throw LinkUpApiException.fromDio(error);
    }
  }

  Future<Map<String, dynamic>> delete(String path) async {
    try {
      final response = await _dio.delete<Map<String, dynamic>>(
        _url(path),
        options: Options(headers: await _headers()),
      );
      return response.data ?? <String, dynamic>{};
    } on DioException catch (error) {
      throw LinkUpApiException.fromDio(error);
    }
  }
}

class LinkUpApiException implements Exception {
  const LinkUpApiException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  factory LinkUpApiException.fromDio(DioException error) {
    final data = error.response?.data;
    if (data is Map && data['error'] is String) {
      return LinkUpApiException(
        data['error'] as String,
        statusCode: error.response?.statusCode,
      );
    }
    if (error.response?.statusCode == 401 ||
        error.response?.statusCode == 403) {
      return LinkUpApiException(
        'Sign in again to continue.',
        statusCode: error.response?.statusCode,
      );
    }
    if (error.response?.statusCode == 429) {
      return const LinkUpApiException(
        'Too many requests. Try again shortly.',
        statusCode: 429,
      );
    }
    return LinkUpApiException(
      'LinkUp service is unavailable right now. Please try again.',
      statusCode: error.response?.statusCode,
    );
  }

  @override
  String toString() => message;
}
