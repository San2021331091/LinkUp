import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

class LiveSignalingClient {
  LiveSignalingClient._(this._channel);

  final WebSocketChannel _channel;
  Stream<Map<String, dynamic>> get messages => _channel.stream.map((event) {
    final decoded = jsonDecode(event as String);
    if (decoded is! Map) throw const FormatException('Invalid signaling message.');
    return Map<String, dynamic>.from(decoded);
  });

  static Future<LiveSignalingClient> connect({
    required String serverUrl,
    required String accessToken,
    required String roomId,
    required String role,
  }) async {
    final configured = Uri.parse(serverUrl.trim());
    final uri = configured.replace(
      scheme: configured.scheme == 'https' ? 'wss' : 'ws',
      path: '${configured.path.replaceFirst(RegExp(r'/$'), '')}/ws',
      queryParameters: {'room': roomId, 'role': role},
    );
    final channel = IOWebSocketChannel.connect(
      uri,
      headers: {'Authorization': 'Bearer $accessToken'},
      connectTimeout: const Duration(seconds: 12),
    );
    await channel.ready;
    return LiveSignalingClient._(channel);
  }

  void send(Map<String, dynamic> message) => _channel.sink.add(jsonEncode(message));

  Future<void> close() async {
    await _channel.sink.close();
  }
}
