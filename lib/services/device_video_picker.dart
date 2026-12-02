import 'dart:io';

import 'package:flutter/services.dart';

class DeviceVideoPicker {
  static const MethodChannel _channel = MethodChannel(
    'linkup/device_video_picker',
  );

  Future<File?> pickFromStorage() async {
    final path = await _channel.invokeMethod<String>('pickVideoFromStorage');
    if (path == null || path.isEmpty) return null;
    return File(path);
  }
}
