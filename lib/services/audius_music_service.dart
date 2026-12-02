import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:path_provider/path_provider.dart';
import 'package:vibely/models/audius_track.dart';

class AudiusMusicService {
  AudiusMusicService()
    : _dio = Dio(
        BaseOptions(
          baseUrl: 'https://api.audius.co/v1',
          connectTimeout: const Duration(seconds: 20),
          receiveTimeout: const Duration(minutes: 2),
        ),
      );

  final Dio _dio;

  String get _apiKey {
    final key = dotenv.isInitialized
        ? dotenv.env['AUDIUS_API_KEY']?.trim()
        : null;

    if (key == null || key.isEmpty) {
      throw StateError('AUDIUS_API_KEY is missing from .env.');
    }

    return key;
  }

  /// Searches all matching Audius tracks.
  /// Does not filter by license or download availability.
  Future<List<AudiusTrack>> searchTracks(String query) async {
    final response = await _dio.get<Map<String, dynamic>>(
      '/tracks/search',
      queryParameters: {'query': query, 'limit': 30},
      options: Options(headers: {'x-api-key': _apiKey}),
    );

    final payload = response.data;
    final data = payload?['data'];

    if (data is! List) {
      throw const FormatException('Audius returned an invalid track list.');
    }

    return data
        .whereType<Map>()
        .map((item) => AudiusTrack.fromJson(Map<String, dynamic>.from(item)))
        .where((track) => track.id.isNotEmpty)
        .toList(growable: false);
  }

  /// Resolves the Audius stream endpoint to its CDN URL for audio preview.
  Future<Uri> getPreviewStreamUri(AudiusTrack track) async {
    if (track.id.isEmpty) {
      throw ArgumentError('Invalid Audius track ID.');
    }

    final response = await _dio.get<ResponseBody>(
      '/tracks/${Uri.encodeComponent(track.id)}/stream',
      queryParameters: {'app_name': 'LinkUp'},
      options: Options(
        headers: {'x-api-key': _apiKey},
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
        'Audius did not return a preview stream URL '
        '(HTTP ${response.statusCode ?? 'unknown'}).',
      );
    }

    if (responseBody != null) {
      await responseBody.stream.listen((_) {}).cancel();
    }

    final streamUri = Uri.parse('https://api.audius.co').resolve(location);
    if (streamUri.scheme != 'https') {
      throw const FormatException(
        'Audius returned an unsafe preview stream URL.',
      );
    }

    return streamUri;
  }

  /// Downloads a track when Audius makes its download endpoint available.
  /// License status is not used as an app-side download filter.
  Future<File> downloadTrack(AudiusTrack track) async {
    if (track.id.isEmpty) {
      throw ArgumentError('Invalid Audius track ID.');
    }

    final response = await _dio.get<ResponseBody>(
      '/tracks/${Uri.encodeComponent(track.id)}/download',
      options: Options(
        headers: {'x-api-key': _apiKey},
        responseType: ResponseType.stream,
        followRedirects: false,
        validateStatus: (status) => status != null && status < 400,
      ),
    );

    var body = response.data;

    if (response.statusCode != null &&
        response.statusCode! >= 300 &&
        response.statusCode! < 400) {
      final location = response.headers.value(HttpHeaders.locationHeader);

      if (location == null) {
        throw const FormatException(
          'Audius did not provide a track download location.',
        );
      }

      final redirectedUri = Uri.parse(
        'https://api.audius.co',
      ).resolve(location);

      if (redirectedUri.scheme != 'https') {
        throw const FormatException('Audius returned an unsafe download URL.');
      }

      final redirectedResponse = await _dio.getUri<ResponseBody>(
        redirectedUri,
        options: Options(responseType: ResponseType.stream),
      );

      body = redirectedResponse.data;
    }

    if (body == null) {
      throw const FormatException('Audius returned an empty audio stream.');
    }

    final directory = await getTemporaryDirectory();

    final file = File(
      '${directory.path}${Platform.pathSeparator}'
      'audius_${track.id}_'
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
        throw const FormatException('The downloaded Audius track is empty.');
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
