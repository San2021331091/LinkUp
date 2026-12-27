import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:vibely/models/video_timeline.dart';

class VideoEditService {
  static const MethodChannel _channel = MethodChannel(
    'linkup/video_audio_editor',
  );

  Future<void> _requireFile(File? file, String label) async {
    if (file == null) return;
    if (!await file.exists() || await file.length() == 0) {
      throw StateError('$label is missing. Choose it again and retry.');
    }
  }

  Future<File> exportEdits({
    required VideoTimeline timeline,
    required double canvasAspectRatio,
    required double backgroundScale,
    File? overlayFile,
    String? overlayType,
    int? overlayDurationMs,
    double overlayX = 0.72,
    double overlayY = 0.72,
    double overlayScale = 0.26,
    double speed = 1,
    double originalVolume = 1,
    double musicVolume = 1,
    File? musicFile,
    int musicTrimStartMs = 0,
    int? musicTrimEndMs,
    int musicDelayMs = 0,
    File? stickerFile,
    File? backgroundFile,
    List<double>? colorMatrix,
  }) async {
    if (!Platform.isAndroid) {
      throw UnsupportedError(
        'Video editing is currently available on Android.',
      );
    }
    if (!canvasAspectRatio.isFinite ||
        canvasAspectRatio < .2 ||
        canvasAspectRatio > 5) {
      throw StateError('Choose a valid aspect ratio and retry.');
    }
    // Fail in Dart with a clear message instead of letting a missing
    // temporary file surface as a raw platform exception from Media3.
    for (final (index, clip) in timeline.clips.indexed) {
      await _requireFile(File(clip.path), 'Clip ${index + 1}');
    }
    await _requireFile(overlayFile, 'The overlay');
    await _requireFile(musicFile, 'The selected music');
    await _requireFile(stickerFile, 'The text/sticker layer');
    await _requireFile(backgroundFile, 'The background');

    String? outputPath;
    try {
      outputPath = await _channel.invokeMethod<String>('applyVideoEdits', {
        'canvasAspectRatio': canvasAspectRatio,
        'backgroundScale': backgroundScale.clamp(.4, 1),
        'segments': timeline.clips.map((clip) => clip.toMap()).toList(),
        'overlayPath': overlayFile?.path,
        'overlayType': overlayType,
        'overlayDurationMs': overlayDurationMs,
        'overlayX': overlayX.clamp(0, 1),
        'overlayY': overlayY.clamp(0, 1),
        'overlayScale': overlayScale.clamp(.12, .5),
        'speed': speed.clamp(.5, 2),
        'originalVolume': originalVolume.clamp(0, 1),
        'musicVolume': musicVolume.clamp(0, 1),
        'musicPath': musicFile?.path,
        'musicTrimStartMs': musicTrimStartMs < 0 ? 0 : musicTrimStartMs,
        'musicTrimEndMs':
            musicTrimEndMs != null && musicTrimEndMs > musicTrimStartMs
            ? musicTrimEndMs
            : null,
        'musicDelayMs': musicDelayMs.clamp(0, 60000),
        'stickerPath': stickerFile?.path,
        'backgroundPath': backgroundFile?.path,
        'colorMatrix': colorMatrix,
      });
    } on PlatformException catch (error) {
      debugPrint('Video export platform error ${error.code}: ${error.details}');
      rethrow;
    }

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
