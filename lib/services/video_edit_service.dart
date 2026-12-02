import 'dart:io';

import 'package:flutter/services.dart';

class VideoEditService {
  static const MethodChannel _channel = MethodChannel(
    'linkup/video_audio_editor',
  );

  Future<File> exportEdits({
    required File videoFile,
    required int trimStartMs,
    required int trimEndMs,
    required double sourceAspectRatio,
    double? cropAspectRatio,
    File? overlayFile,
    String? overlayType,
    double overlayX = 0.72,
    double overlayY = 0.72,
    double overlayScale = 0.26,
  }) async {
    if (!Platform.isAndroid) {
      throw UnsupportedError(
        'Video editing is currently available on Android.',
      );
    }

    final outputPath = await _channel.invokeMethod<String>('applyVideoEdits', {
      'videoPath': videoFile.path,
      'trimStartMs': trimStartMs,
      'trimEndMs': trimEndMs,
      'sourceAspectRatio': sourceAspectRatio,
      'cropAspectRatio': cropAspectRatio,
      'overlayPath': overlayFile?.path,
      'overlayType': overlayType,
      'overlayX': overlayX,
      'overlayY': overlayY,
      'overlayScale': overlayScale,
    });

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
