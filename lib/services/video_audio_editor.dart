import 'dart:io';

import 'package:flutter/services.dart';

class VideoAudioEditor {
  static const MethodChannel _channel = MethodChannel(
    'linkup/video_audio_editor',
  );

  Future<File> addAudioTrack({
    required File videoFile,
    required File audioFile,
  }) async {
    if (!Platform.isAndroid) {
      throw UnsupportedError('Adding a music track is currently Android-only.');
    }

    final outputPath = await _channel.invokeMethod<String>(
      'addAudioTrackToVideo',
      {'videoPath': videoFile.path, 'audioPath': audioFile.path},
    );
    if (outputPath == null || outputPath.isEmpty) {
      throw StateError('The video editor did not return an output file.');
    }

    final outputFile = File(outputPath);
    if (!await outputFile.exists() || await outputFile.length() == 0) {
      throw StateError('The edited video file was not created.');
    }
    return outputFile;
  }
}
