class JamendoTrack {
  const JamendoTrack({
    required this.id,
    required this.title,
    required this.artist,
    required this.durationSeconds,
    required this.license,
    required this.permalink,
    required this.isDownloadable,
    this.previewUrl,
  });

  final String id;
  final String title;
  final String artist;
  final int durationSeconds;
  final String license;
  final String permalink;
  final bool isDownloadable;
  final String? previewUrl;

  bool get canBeAddedToVideo =>
      id.isNotEmpty && isDownloadable && _hasReuseLicense(license);

  String get attributionUrl {
    if (permalink.isEmpty) return 'https://www.jamendo.com/track/$id';
    if (permalink.startsWith('/') && !permalink.startsWith('//')) {
      return 'https://jamendo.co$permalink';
    }
    return permalink;
  }

  String get licenseLabel {
    final value = license.trim();
    if (value.isEmpty) return 'License unavailable';
    final match = RegExp(r'/licenses/([a-z-]+)/([0-9.]+)').firstMatch(value);
    if (match == null) return value;
    return 'CC ${match.group(1)!.toUpperCase()} ${match.group(2)}';
  }

  factory JamendoTrack.fromJson(Map<String, dynamic> json) {
    // Accepts both Jamendo's raw shape and the LinkUp API's normalized
    // music search shape.
    final rawDuration = json['duration'] ?? json['duration_seconds'];
    final rawDownloadable =
        json['audiodownload_allowed'] ??
        json['downloadable'] ??
        json['is_downloadable'];
    final access = json['access'];
    final blocked =
        json['is_download_gated'] == true ||
        (access is Map && access['download'] == false);
    final licenseUrl = json['license_ccurl']?.toString().trim() ?? '';
    final license = licenseUrl.isEmpty
        ? (json['license']?.toString().trim() ?? '')
        : licenseUrl;

    return JamendoTrack(
      id: json['id']?.toString() ?? '',
      title: (json['name'] ?? json['title'])?.toString().trim() ?? '',
      artist:
          (json['artist_name'] ?? json['artist'] ?? json['user']?['name'])
                  ?.toString()
                  .trim()
                  .isNotEmpty ==
              true
          ? (json['artist_name'] ?? json['artist'] ?? json['user']?['name'])
                .toString()
                .trim()
          : 'Unknown artist',
      durationSeconds: rawDuration is num ? rawDuration.toInt() : 0,
      license: license,
      permalink: (json['shareurl'] ?? json['permalink'])?.toString() ?? '',
      isDownloadable:
          !blocked && (rawDownloadable == true || rawDownloadable == 1),
      previewUrl: (json['preview_url'] ?? json['audio'])?.toString(),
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
