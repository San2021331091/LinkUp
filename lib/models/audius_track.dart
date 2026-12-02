class AudiusTrack {
  const AudiusTrack({
    required this.id,
    required this.title,
    required this.artist,
    required this.durationSeconds,
    required this.license,
    required this.permalink,
    required this.isDownloadable,
  });

  final String id;
  final String title;
  final String artist;
  final int durationSeconds;
  final String license;
  final String permalink;
  final bool isDownloadable;

  bool get canBeAddedToVideo =>
      id.isNotEmpty && isDownloadable && _hasReuseLicense(license);

  String get attributionUrl =>
      'https://audius.co${permalink.startsWith('/') ? permalink : '/$permalink'}';

  factory AudiusTrack.fromJson(Map<String, dynamic> json) {
    final user = json['user'] is Map
        ? Map<String, dynamic>.from(json['user'] as Map)
        : const <String, dynamic>{};
    final rawDuration = json['duration'];

    return AudiusTrack(
      id: json['id']?.toString() ?? '',
      title: json['title']?.toString().trim() ?? '',
      artist: user['name']?.toString().trim().isNotEmpty == true
          ? user['name'].toString().trim()
          : user['handle']?.toString().trim() ?? 'Unknown artist',
      durationSeconds: rawDuration is num ? rawDuration.toInt() : 0,
      license: json['license']?.toString().trim() ?? '',
      permalink: json['permalink']?.toString() ?? '',
      isDownloadable: json['is_downloadable'] == true,
    );
  }

  static bool _hasReuseLicense(String license) {
    final normalized = license.trim().toLowerCase();
    return const {
      'cc0',
      'cc0 1.0 universal',
      'cc-by',
      'cc-by-4.0',
      'creative commons zero',
      'creative commons attribution',
      'creative commons attribution 4.0 international',
      'public domain',
    }.contains(normalized);
  }
}
