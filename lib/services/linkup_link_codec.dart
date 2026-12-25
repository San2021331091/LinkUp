/// Pure LinkUp share-link encoding/decoding (no Flutter imports, so it
/// can be unit-tested without compiling the whole app).
///
/// A shared video never exposes its Cloudinary file URL:
///   linkup://video/<video-id>
///   https://<web-host>/v/<video-id>
/// Profiles: linkup://profile/<user-id> and /p/<user-id>.
class LinkUpLinkCodec {
  /// The deployed Netlify site that backs LinkUp app links. Shared
  /// links use this by default so they open the app (or its landing
  /// page) instead of exposing a Cloudinary file URL.
  static const defaultWebBase = 'https://leafy-tulumba-d38c23.netlify.app';

  static Uri? _webBase(String? baseUrl) {
    final rawBase = (baseUrl?.trim().isNotEmpty ?? false)
        ? baseUrl!.trim()
        : defaultWebBase;
    if (rawBase.isEmpty) return null;
    final parsed = Uri.tryParse(
      rawBase.contains('://') ? rawBase : 'https://$rawBase',
    );
    if (parsed == null ||
        !parsed.hasAuthority ||
        (parsed.scheme != 'http' && parsed.scheme != 'https')) {
      return null;
    }
    return parsed;
  }

  static Uri _link({
    required String appHost,
    required String webSegment,
    required String id,
    String? baseUrl,
  }) {
    final cleanId = id.trim();
    final base = _webBase(baseUrl);
    if (base != null) {
      final path = base.pathSegments
          .where((segment) => segment.isNotEmpty)
          .toList();
      return base.replace(
        pathSegments: [...path, webSegment, cleanId],
        query: null,
        fragment: null,
      );
    }
    return Uri(scheme: 'linkup', host: appHost, pathSegments: [cleanId]);
  }

  static Uri profileUri({required String userId, String? baseUrl}) => _link(
    appHost: 'profile',
    webSegment: 'p',
    id: userId,
    baseUrl: baseUrl,
  );

  static Uri videoUri({required String videoId, String? baseUrl}) => _link(
    appHost: 'video',
    webSegment: 'v',
    id: videoId,
    baseUrl: baseUrl,
  );

  static String? _cleanId(String value) {
    final cleaned = value.trim();
    if (cleaned.isEmpty || cleaned.length > 128) return null;
    return cleaned;
  }

  static String? _idFromUri(
    Uri uri, {
    required String appHost,
    required Set<String> webSegments,
  }) {
    if (uri.scheme == 'linkup' && uri.host == appHost) {
      return uri.pathSegments.isEmpty ? null : _cleanId(uri.pathSegments[0]);
    }
    if ((uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.pathSegments.length >= 2 &&
        webSegments.contains(uri.pathSegments[0])) {
      return _cleanId(uri.pathSegments[1]);
    }
    return null;
  }

  static String? profileUserIdFromUri(Uri uri) =>
      _idFromUri(uri, appHost: 'profile', webSegments: const {'p', 'profile'});

  static String? videoIdFromUri(Uri uri) =>
      _idFromUri(uri, appHost: 'video', webSegments: const {'v', 'video'});
}
