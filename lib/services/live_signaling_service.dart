import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// WebSocket client for live-stream signaling in the LinkUp Hono API
/// (Durable Object per room). The URI comes from
/// LinkUpApiService.signalingUri; there is no separate signaling
/// server or LIVE_SIGNALING_URL anymore.
class LiveSignalingClient {
  LiveSignalingClient._(this._channel);

  final WebSocketChannel _channel;
  Stream<Map<String, dynamic>> get messages => _channel.stream.map((event) {
    final decoded = jsonDecode(event as String);
    if (decoded is! Map) {
      throw const FormatException('Invalid signaling message.');
    }
    return Map<String, dynamic>.from(decoded);
  });

  static Future<LiveSignalingClient> connect({
    required Uri uri,
    required String accessToken,
  }) async {
    final channel = IOWebSocketChannel.connect(
      uri,
      headers: {'Authorization': 'Bearer $accessToken'},
      connectTimeout: const Duration(seconds: 12),
    );
    await channel.ready;
    return LiveSignalingClient._(channel);
  }

  void send(Map<String, dynamic> message) =>
      _channel.sink.add(jsonEncode(message));

  Future<void> close() async {
    await _channel.sink.close();
  }
}
