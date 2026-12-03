class JamendoTrack {
  const JamendoTrack({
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
      permalink.isNotEmpty ? permalink : 'https://www.jamendo.com/track/$id';

  String get licenseLabel {
    final value = license.trim();
    if (value.isEmpty) return 'License unavailable';
    final match = RegExp(r'/licenses/([a-z-]+)/([0-9.]+)').firstMatch(value);
    if (match == null) return value;
    return 'CC ${match.group(1)!.toUpperCase()} ${match.group(2)}';
  }

  factory JamendoTrack.fromJson(Map<String, dynamic> json) {
    final rawDuration = json['duration'];
    final rawDownloadable = json['audiodownload_allowed'];
    final licenseUrl = json['license_ccurl']?.toString().trim() ?? '';
    final license = licenseUrl.isEmpty
        ? (json['license']?.toString().trim() ?? '')
        : licenseUrl;

    return JamendoTrack(
      id: json['id']?.toString() ?? '',
      title: (json['name'] ?? json['title'])?.toString().trim() ?? '',
      artist: (json['artist_name'] ?? json['user']?['name'])
              ?.toString()
              .trim()
              .isNotEmpty ==
          true
          ? (json['artist_name'] ?? json['user']?['name']).toString().trim()
          : 'Unknown artist',
      durationSeconds: rawDuration is num ? rawDuration.toInt() : 0,
      license: license,
      permalink: (json['shareurl'] ?? json['permalink'])?.toString() ?? '',
      isDownloadable: rawDownloadable == true || rawDownloadable == 1,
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
