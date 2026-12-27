import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:path_provider/path_provider.dart';
import 'package:vibely/authentication/supabase_auth.dart';
import 'package:vibely/models/jamendo_track.dart';
import 'package:vibely/services/linkup_api_service.dart';

class JamendoDownloadException implements Exception {
  const JamendoDownloadException(this.message);

  final String message;

  @override
  String toString() => message;
}

class JamendoMusicService {
  JamendoMusicService()
    : _dio = Dio(
        BaseOptions(
          baseUrl: 'https://api.jamendo.com/v3.0',
          connectTimeout: const Duration(seconds: 20),
          receiveTimeout: const Duration(minutes: 2),
        ),
      );

  final Dio _dio;

  String get _apiKey {
    final key = dotenv.isInitialized
        ? dotenv.env['JAMENDO_CLIENT_ID']?.trim()
        : null;

    if (key == null || key.isEmpty) {
      throw StateError('JAMENDO_CLIENT_ID is missing from .env.');
    }

    return key;
  }

  /// Searches Jamendo through the LinkUp API when configured (client
  /// ID stays on the Worker), otherwise directly with the app key.
  Future<List<JamendoTrack>> searchTracks(String query) async {
    if (LinkUpApiService.isConfigured) {
      final result = await LinkUpApiService().get(
        '/v1/music/search',
        queryParameters: {'source': 'jamendo', 'q': query},
      );
      final raw = result['tracks'];
      if (raw is! List) {
        throw const FormatException(
          'LinkUp Audio returned an invalid track list.',
        );
      }
      return raw
          .whereType<Map>()
          .map((item) => JamendoTrack.fromJson(Map<String, dynamic>.from(item)))
          .where((track) => track.id.isNotEmpty)
          .toList(growable: false);
    }
    final response = await _dio.get<Map<String, dynamic>>(
      '/tracks',
      queryParameters: {
        'client_id': _apiKey,
        'format': 'json',
        if (query.isNotEmpty) 'search': query,
        if (query.isEmpty) 'order': 'popularity_total',
        'limit': 30,
        'audioformat': 'mp31',
        'audiodlformat': 'mp32',
      },
    );

    final payload = response.data;
    final data = payload?['results'];

    if (data is! List) {
      throw FormatException(
        'LinkUp Audio returned an invalid track list: '
        '${payload?['headers']?['error_message'] ?? 'unknown response'}',
      );
    }

    return data
        .whereType<Map>()
        .map((item) => JamendoTrack.fromJson(Map<String, dynamic>.from(item)))
        .where((track) => track.id.isNotEmpty)
        .toList(growable: false);
  }

  Future<Uri> _resolveApiFileUri(JamendoTrack track, String action) async {
    final token =
        SupabaseAuth.maybeClient?.auth.currentSession?.accessToken ?? '';
    final response = await Dio().get<ResponseBody>(
      '${LinkUpApiService.baseUrl}/v1/music/jamendo/${track.id}/file',
      queryParameters: {'action': action},
      options: Options(
        responseType: ResponseType.stream,
        followRedirects: false,
        validateStatus: (status) => status != null && status < 400,
        headers: {'Authorization': 'Bearer $token'},
      ),
    );
    await response.data?.stream.listen((_) {}).cancel();
    final location = response.headers.value(HttpHeaders.locationHeader);
    if (location == null) {
      throw const FormatException('LinkUp Audio did not return an audio file.');
    }
    final uri = Uri.parse(location);
    if (uri.scheme != 'https') {
      throw const FormatException('LinkUp Audio returned an unsafe audio URL.');
    }
    return uri;
  }

  /// Resolves Jamendo's track file endpoint to its CDN preview URL.
  Future<Uri> getPreviewStreamUri(JamendoTrack track) async {
    if (track.id.isEmpty) {
      throw ArgumentError('Invalid LinkUp Audio track ID.');
    }
    final previewUrl = track.previewUrl?.trim() ?? '';
    if (previewUrl.isNotEmpty) return Uri.parse(previewUrl);
    if (LinkUpApiService.isConfigured) {
      return _resolveApiFileUri(track, 'stream');
    }

    final response = await _dio.get<ResponseBody>(
      '/tracks/file',
      queryParameters: {
        'client_id': _apiKey,
        'id': track.id,
        'action': 'stream',
        'audioformat': 'mp31',
      },
      options: Options(
        responseType: ResponseType.stream,
        followRedirects: false,
        validateStatus: (status) => status != null && status < 400,
      ),
    );

    final location = response.headers.value(HttpHeaders.locationHeader);
    final responseBody = response.data;

    if (response.statusCode == null ||
        response.statusCode! < 300 ||
        response.statusCode! >= 400 ||
        location == null) {
      if (responseBody != null) {
        await responseBody.stream.listen((_) {}).cancel();
      }
      throw FormatException(
        'LinkUp Audio did not return a preview stream URL '
        '(HTTP ${response.statusCode ?? 'unknown'}).',
      );
    }

    if (responseBody != null) {
      await responseBody.stream.listen((_) {}).cancel();
    }

    final streamUri = Uri.parse('https://api.jamendo.com').resolve(location);
    if (streamUri.scheme != 'https') {
      throw const FormatException(
        'LinkUp Audio returned an unsafe preview stream URL.',
      );
    }

    return streamUri;
  }

  /// Downloads a track when Jamendo makes its download endpoint available.
  /// License status is not used as an app-side download filter.
  Future<File> downloadTrack(JamendoTrack track) async {
    if (track.id.isEmpty) {
      throw ArgumentError('Invalid LinkUp Audio track ID.');
    }
    const unavailable = JamendoDownloadException(
      'This track is unavailable for download. Choose another track or use audio from your device.',
    );
    if (!track.isDownloadable) throw unavailable;

    try {
      return await _downloadAudioFile(track);
    } on DioException catch (error) {
      if (const {403, 404, 410}.contains(error.response?.statusCode)) {
        throw unavailable;
      }
      throw const JamendoDownloadException(
        'The LinkUp Audio download failed. Try again or use audio from your device.',
      );
    }
  }

  Future<File> _downloadAudioFile(JamendoTrack track) async {
    if (LinkUpApiService.isConfigured) {
      final uri = await _resolveApiFileUri(track, 'download');
      final directory = await getTemporaryDirectory();
      final file = File(
        '${directory.path}${Platform.pathSeparator}'
        'jamendo_${track.id}_${DateTime.now().millisecondsSinceEpoch}.audio',
      );
      await Dio().download(uri.toString(), file.path);
      if (!await file.exists() || await file.length() == 0) {
        throw const FormatException(
          'The downloaded LinkUp Audio track is empty.',
        );
      }
      return file;
    }
    final response = await _dio.get<ResponseBody>(
      '/tracks/file',
      queryParameters: {
        'client_id': _apiKey,
        'id': track.id,
        'action': 'download',
        'audioformat': 'mp32',
      },
      options: Options(
        responseType: ResponseType.stream,
        followRedirects: false,
        validateStatus: (status) => status != null && status < 400,
      ),
    );

    var body = response.data;

    if (response.statusCode != null &&
        response.statusCode! >= 300 &&
        response.statusCode! < 400) {
      await body?.stream.listen((_) {}).cancel();
      final location = response.headers.value(HttpHeaders.locationHeader);

      if (location == null) {
        throw const FormatException(
          'LinkUp Audio did not provide a track download location.',
        );
      }

      final redirectedUri = response.realUri.resolve(location);

      if (redirectedUri.scheme != 'https') {
        throw const FormatException(
          'LinkUp Audio returned an unsafe download URL.',
        );
      }

      final redirectedResponse = await _dio.getUri<ResponseBody>(
        redirectedUri,
        options: Options(responseType: ResponseType.stream),
      );

      body = redirectedResponse.data;
    }

    if (body == null) {
      throw const FormatException(
        'LinkUp Audio returned an empty audio stream.',
      );
    }

    final directory = await getTemporaryDirectory();

    final file = File(
      '${directory.path}${Platform.pathSeparator}'
      'jamendo_${track.id}_'
      '${DateTime.now().millisecondsSinceEpoch}.audio',
    );

    final sink = file.openWrite();

    try {
      await for (final chunk in body.stream) {
        sink.add(chunk);
      }

      await sink.flush();
      await sink.close();

      if (await file.length() == 0) {
        throw const FormatException(
          'The downloaded LinkUp Audio track is empty.',
        );
      }

      return file;
    } catch (_) {
      await sink.close();

      if (await file.exists()) {
        await file.delete();
      }

      rethrow;
    }
  }
}
