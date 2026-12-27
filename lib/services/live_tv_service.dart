import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

/// One live TV channel from the checked M3U playlists.
/// Only channels whose stream actually answered during the check
/// are bundled in assets/live_tv_channels.json.
class LiveTvChannel {
  final String name;
  final String category;
  final String url;
  final String logo;
  final Map<String, String> headers;

  const LiveTvChannel({
    required this.name,
    required this.category,
    required this.url,
    required this.logo,
    required this.headers,
  });

  factory LiveTvChannel.fromJson(String category, Map<String, dynamic> json) {
    final rawHeaders = json['headers'];
    return LiveTvChannel(
      name: json['name']?.toString() ?? 'Channel',
      category: category,
      url: json['url']?.toString() ?? '',
      logo: json['logo']?.toString() ?? '',
      headers: rawHeaders is Map
          ? rawHeaders.map(
              (key, value) => MapEntry(key.toString(), value.toString()),
            )
          : const {},
    );
  }
}

class LiveTvService {
  LiveTvService._();

  static List<LiveTvChannel>? _cache;
  static String checkedAt = '';

  static const categoryLabels = <String, String>{
    'news': 'News',
    'entertainment': 'Entertainment',
    'movies': 'Movies',
    'sports': 'Sports',
    'series': 'Series',
    'documentary': 'Documentary',
    'animation': 'Animation',
    'comedy': 'Comedy',
    'family': 'Family',
  };

  static Future<List<LiveTvChannel>> loadChannels() async {
    if (_cache != null) return _cache!;
    final raw = await rootBundle.loadString('assets/live_tv_channels.json');
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    checkedAt = decoded['checked_at']?.toString() ?? '';
    final categories = decoded['categories'] as Map<String, dynamic>? ?? {};
    final channels = <LiveTvChannel>[];
    for (final entry in categories.entries) {
      final list = entry.value as List? ?? const [];
      for (final item in list) {
        if (item is Map) {
          final channel = LiveTvChannel.fromJson(
            entry.key,
            Map<String, dynamic>.from(item),
          );
          if (channel.url.isNotEmpty) channels.add(channel);
        }
      }
    }
    _cache = channels;
    return channels;
  }
}
