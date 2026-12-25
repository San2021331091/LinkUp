class Video {
  final String? id;
  final String? artistSongName;
  final String? audioTrackName;
  final String? descriptionTags;
  final String? videoUrl;
  final String? thumbnailUrl;
  final String? userId;
  final int? likesCount;
  final int? commentsCount;
  final int? viewsCount;
  final int? sharesCount;
  final int? skipCount;
  final int? completeCount;
  final double? avgWatchSeconds;
  final DateTime? createdAt;

  /// Prefer the dedicated field, then recover credits from older posts.
  String? get feedAudioTrackName {
    final savedName = audioTrackName
        ?.replaceAll(RegExp(r'https?://\S+'), '')
        .replaceAll(RegExp(r'\s*[•\-]\s*$'), '')
        .trim();
    if (savedName != null && savedName.isNotEmpty) return savedName;

    final description = descriptionTags ?? '';
    final legacyCredit = RegExp(
      r'(?:^|\n)Music:\s*([^\r\n]+)',
      caseSensitive: false,
    ).firstMatch(description)?.group(1)?.trim();
    if (legacyCredit == null || legacyCredit.isEmpty) return null;

    var name = legacyCredit;
    for (final marker in [' (Jamendo,', ' (JioSaavn', ' • http', ' - http']) {
      final at = name.indexOf(marker);
      if (at > 0) name = name.substring(0, at);
    }
    name = name.replaceAll(RegExp(r'https?://\S+'), '').trim();
    return name.isEmpty ? null : name;
  }

  /// Description without the legacy "Music: ... URL" credit line.
  /// The audio name belongs in the black audio pill on the video
  /// (Facebook Reels style), never as a raw URL in the caption.
  String get cleanDescription {
    final lines = (descriptionTags ?? '').split('\n');
    final kept = lines.where((line) {
      final trimmed = line.trim();
      if (RegExp(r'^Music:', caseSensitive: false).hasMatch(trimmed)) {
        return false;
      }
      return true;
    });
    return kept.join('\n').trim();
  }

  Video({
    this.id,
    this.artistSongName,
    this.audioTrackName,
    this.descriptionTags,
    this.videoUrl,
    this.thumbnailUrl,
    this.userId,
    this.likesCount,
    this.commentsCount,
    this.viewsCount,
    this.sharesCount,
    this.skipCount,
    this.completeCount,
    this.avgWatchSeconds,
    this.createdAt,
  });

  /// Convert Supabase JSON → Dart Object
  factory Video.fromJson(Map<String, dynamic> json) {
    return Video(
      id: json['id']?.toString(),
      artistSongName: json['artist_song_name'] ?? '',
      audioTrackName: json['audio_track_name']?.toString(),
      descriptionTags: json['description_tags'] ?? '',
      videoUrl: json['video_url'] ?? '',
      thumbnailUrl: json['thumbnail_url'] ?? '',
      userId: json['user_id'] ?? '',
      likesCount: json['likes_count'] ?? 0,
      commentsCount: json['comments_count'] ?? 0,
      viewsCount: json['views_count'] ?? 0,
      sharesCount: json['shares_count'] ?? 0,
      skipCount: json['skip_count'] ?? 0,
      completeCount: json['complete_count'] ?? 0,
      avgWatchSeconds: ((json['watch_samples'] ?? 0) as num) > 0
          ? ((json['total_watch_seconds'] ?? 0) as num).toDouble() /
                ((json['watch_samples'] ?? 1) as num).toDouble()
          : 0,
      createdAt: json['created_at'] != null
          ? DateTime.parse(json['created_at'])
          : null,
    );
  }
  
  Map<String, dynamic> toJson() {
    return {
      "id": id,
      "artist_song_name": artistSongName,
      "audio_track_name": audioTrackName,
      "description_tags": descriptionTags,
      "video_url": videoUrl,
      "thumbnail_url": thumbnailUrl,
      "user_id": userId,
      "likes_count": likesCount,
      "comments_count": commentsCount,
      "views_count": viewsCount,
      "shares_count": sharesCount,
      "created_at": createdAt?.toIso8601String(),
    };
  }

  Video copyWith({
    String? id,
    String? artistSongName,
    String? audioTrackName,
    String? descriptionTags,
    String? videoUrl,
    String? thumbnailUrl,
    String? userId,
    int? likesCount,
    int? commentsCount,
    int? viewsCount,
    int? sharesCount,
    DateTime? createdAt,
  }) {
    return Video(
      id: id ?? this.id,
      artistSongName: artistSongName ?? this.artistSongName,
      audioTrackName: audioTrackName ?? this.audioTrackName,
      descriptionTags: descriptionTags ?? this.descriptionTags,
      videoUrl: videoUrl ?? this.videoUrl,
      thumbnailUrl: thumbnailUrl ?? this.thumbnailUrl,
      userId: userId ?? this.userId,
      likesCount: likesCount ?? this.likesCount,
      commentsCount: commentsCount ?? this.commentsCount,
      viewsCount: viewsCount ?? this.viewsCount,
      sharesCount: sharesCount ?? this.sharesCount,
      skipCount: this.skipCount,
      completeCount: this.completeCount,
      avgWatchSeconds: this.avgWatchSeconds,
      createdAt: createdAt ?? this.createdAt,
    );
  }
}
