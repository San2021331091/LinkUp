import 'dart:io';

import 'package:flutter/services.dart';

class DeviceVideoPicker {
  static const MethodChannel _channel = MethodChannel(
    'linkup/device_video_picker',
  );

  void onSharedVideo(void Function()? callback) {
    _channel.setMethodCallHandler(
      callback == null
          ? null
          : (call) async {
              if (call.method == 'sharedVideoAvailable') callback();
            },
    );
  }

  Future<File?> takeSharedVideo() async {
    if (!Platform.isAndroid) return null;
    final path = await _channel.invokeMethod<String>('takeSharedVideo');
    return path == null || path.isEmpty ? null : File(path);
  }

  Future<File?> pickFromStorage() async {
    final path = await _channel.invokeMethod<String>('pickVideoFromStorage');
    if (path == null || path.isEmpty) return null;
    return File(path);
  }
}
