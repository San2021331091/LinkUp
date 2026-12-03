import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibely/models/video.dart';

class DownloadedVideo {
  const DownloadedVideo({
    required this.videoId,
    required this.title,
    required this.path,
    required this.sourceUrl,
    required this.downloadedAt,
  });

  final String videoId;
  final String title;
  final String path;
  final String sourceUrl;
  final DateTime downloadedAt;

  factory DownloadedVideo.fromJson(Map<String, dynamic> json) =>
      DownloadedVideo(
        videoId: json['videoId'] as String,
        title: json['title'] as String,
        path: json['path'] as String,
        sourceUrl: json['sourceUrl'] as String,
        downloadedAt: DateTime.parse(json['downloadedAt'] as String),
      );

  Map<String, dynamic> toJson() => {
    'videoId': videoId,
    'title': title,
    'path': path,
    'sourceUrl': sourceUrl,
    'downloadedAt': downloadedAt.toIso8601String(),
  };
}

class VideoDownloadService {
  VideoDownloadService._();

  static final VideoDownloadService instance = VideoDownloadService._();
  static const _recordsKey = 'linkup_downloaded_videos';

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 30),
      receiveTimeout: const Duration(minutes: 10),
    ),
  );

  Future<DownloadedVideo> download(
    Video video, {
    void Function(int received, int total)? onProgress,
  }) async {
    final id = video.id?.trim() ?? '';
    final url = video.videoUrl?.trim() ?? '';
    if (id.isEmpty || url.isEmpty) {
      throw const FormatException('This video has no downloadable file.');
    }

    return downloadUrl(
      videoId: id,
      title: (video.artistSongName?.trim().isNotEmpty ?? false)
          ? video.artistSongName!.trim()
          : 'LinkUp video',
      url: url,
      onProgress: onProgress,
    );
  }

  Future<DownloadedVideo> downloadUrl({
    required String videoId,
    required String title,
    required String url,
    Map<String, String>? headers,
    bool requireVideo = false,
    void Function(int received, int total)? onProgress,
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
      throw const FormatException('This video link is invalid.');
    }

    final file = await _downloadFile(
      videoId,
      title,
      _videoExtension(requireVideo ? title : uri.path),
    );

    try {
      final response = await _dio.download(
        url,
        file.path,
        deleteOnError: true,
        options: Options(headers: headers),
        onReceiveProgress: onProgress,
      );
      if (requireVideo) {
        final type = response.headers
            .value(Headers.contentTypeHeader)
            ?.split(';')
            .first;
        if ((type != null &&
                !type.startsWith('video/') &&
                type != 'application/octet-stream') ||
            await file.length() == 0) {
          throw const FormatException('The download did not contain a video.');
        }
      }
    } catch (_) {
      if (await file.exists()) await file.delete();
      rethrow;
    }

    return _register(
      videoId: videoId,
      title: title,
      path: file.path,
      sourceUrl: url,
    );
  }

  Future<DownloadedVideo> saveLocalFile(
    File source, {
    required String title,
    required String sourceUrl,
  }) async {
    final videoId = 'local-${DateTime.now().microsecondsSinceEpoch}';
    final file = await _downloadFile(
      videoId,
      title,
      _videoExtension(source.path),
    );
    await source.copy(file.path);
    return _register(
      videoId: videoId,
      title: title,
      path: file.path,
      sourceUrl: sourceUrl,
    );
  }

  Future<File> _downloadFile(
    String videoId,
    String title,
    String extension,
  ) async {
    final externalRoot = await getExternalStorageDirectory();
    final appRoot = externalRoot ?? await getApplicationDocumentsDirectory();
    final directory = Directory(
      '${appRoot.path}${Platform.pathSeparator}LinkUp${Platform.pathSeparator}Downloads',
    );
    await directory.create(recursive: true);
    final safeTitle = title.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_');
    final safeId = videoId.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_');
    return File(
      '${directory.path}${Platform.pathSeparator}${safeTitle}_$safeId.$extension',
    );
  }

  Future<DownloadedVideo> _register({
    required String videoId,
    required String title,
    required String path,
    required String sourceUrl,
  }) async {
    final record = DownloadedVideo(
      videoId: videoId,
      title: title,
      path: path,
      sourceUrl: sourceUrl,
      downloadedAt: DateTime.now(),
    );
    final records = await list();
    records.removeWhere((item) => item.videoId == videoId);
    records.insert(0, record);
    await _save(records);
    return record;
  }

  Future<List<DownloadedVideo>> list() async {
    final preferences = await SharedPreferences.getInstance();
    final stored = preferences.getStringList(_recordsKey) ?? const [];
    final records = <DownloadedVideo>[];
    for (final value in stored) {
      try {
        final record = DownloadedVideo.fromJson(
          jsonDecode(value) as Map<String, dynamic>,
        );
        if (await File(record.path).exists()) records.add(record);
      } catch (_) {
        // Ignore old or incomplete entries and keep the rest of the library.
      }
    }
    return records;
  }

  Future<void> remove(DownloadedVideo video) async {
    final file = File(video.path);
    if (await file.exists()) await file.delete();
    final records = await list();
    records.removeWhere((item) => item.videoId == video.videoId);
    await _save(records);
  }

  Future<void> _save(List<DownloadedVideo> records) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setStringList(
      _recordsKey,
      records.map((record) => jsonEncode(record.toJson())).toList(),
    );
  }

  String _videoExtension(String path) {
    final extension = path.split('.').last.toLowerCase();
    return const {'mp4', 'm4v', 'mov', 'webm'}.contains(extension)
        ? extension
        : 'mp4';
  }
}
