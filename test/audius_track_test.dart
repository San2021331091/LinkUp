import 'package:flutter_test/flutter_test.dart';
import 'package:vibely/models/audius_track.dart';

void main() {
  group('AudiusTrack.canBeAddedToVideo', () {
    test('allows downloadable Creative Commons Attribution tracks', () {
      final track = AudiusTrack.fromJson({
        'id': 'track-1',
        'title': 'Licensed track',
        'duration': 90,
        'license': 'Creative Commons Attribution',
        'is_downloadable': true,
        'permalink': '/artist/licensed-track',
        'user': {'name': 'Artist'},
      });

      expect(track.canBeAddedToVideo, isTrue);
      expect(track.artist, 'Artist');
      expect(track.attributionUrl, 'https://audius.co/artist/licensed-track');
    });

    test('rejects all-rights-reserved and non-downloadable tracks', () {
      const allRightsReserved = AudiusTrack(
        id: 'track-2',
        title: 'Protected track',
        artist: 'Artist',
        durationSeconds: 90,
        license: 'All rights reserved',
        permalink: '/artist/protected-track',
        isDownloadable: true,
      );
      const notDownloadable = AudiusTrack(
        id: 'track-3',
        title: 'Unavailable track',
        artist: 'Artist',
        durationSeconds: 90,
        license: 'CC-BY',
        permalink: '/artist/unavailable-track',
        isDownloadable: false,
      );

      expect(allRightsReserved.canBeAddedToVideo, isFalse);
      expect(notDownloadable.canBeAddedToVideo, isFalse);
    });
  });
}
