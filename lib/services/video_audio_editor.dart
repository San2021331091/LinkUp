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

  Future<File?> pickAudioFromDevice() async {
    if (!Platform.isAndroid) {
      throw UnsupportedError('Choosing audio files is currently Android-only.');
    }
    final path = await _channel.invokeMethod<String>('pickAudioFromDevice');
    if (path == null || path.isEmpty) return null;
    final audioFile = File(path);
    if (!await audioFile.exists() || await audioFile.length() == 0) {
      throw StateError('The selected audio file could not be opened.');
    }
    return audioFile;
  }
}
