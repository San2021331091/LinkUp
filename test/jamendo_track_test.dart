import 'package:flutter_test/flutter_test.dart';
import 'package:vibely/models/jamendo_track.dart';
import 'package:vibely/services/jamendo_music_service.dart';

void main() {
  test('unavailable downloads are rejected before making a request', () async {
    for (final metadata in [
      {'is_downloadable': false},
      {'is_downloadable': true, 'is_download_gated': true},
      {
        'is_downloadable': true,
        'access': {'download': false},
      },
      {'downloadable': true, 'is_download_gated': true},
      {
        'audiodownload_allowed': true,
        'access': {'download': false},
      },
    ]) {
      final track = JamendoTrack.fromJson({'id': 'preview-only', ...metadata});
      expect(track.isDownloadable, isFalse);
      await expectLater(
        JamendoMusicService().downloadTrack(track),
        throwsA(isA<JamendoDownloadException>()),
      );
    }
  });

  group('JamendoTrack.canBeAddedToVideo', () {
    test('allows downloadable Creative Commons Attribution tracks', () {
      final track = JamendoTrack.fromJson({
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
      expect(track.attributionUrl, 'https://jamendo.co/artist/licensed-track');
    });

    test('rejects all-rights-reserved and non-downloadable tracks', () {
      const allRightsReserved = JamendoTrack(
        id: 'track-2',
        title: 'Protected track',
        artist: 'Artist',
        durationSeconds: 90,
        license: 'All rights reserved',
        permalink: '/artist/protected-track',
        isDownloadable: true,
      );
      const notDownloadable = JamendoTrack(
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
