import 'package:flutter_test/flutter_test.dart';
import 'package:kalpkrut_beats/core/utils/language_filter.dart';
import 'package:kalpkrut_beats/domain/models/album.dart';
import 'package:kalpkrut_beats/domain/models/artist.dart';
import 'package:kalpkrut_beats/domain/models/audio_quality.dart';
import 'package:kalpkrut_beats/domain/models/media_type.dart';
import 'package:kalpkrut_beats/domain/models/track.dart';

Track _t(String title, {String lang = '', String artist = 'Someone'}) {
  return Track(
    id: 'custom_api:track:$title',
    providerId: 'custom_api',
    providerTrackId: title,
    title: title,
    artists: <Artist>[
      Artist(id: 'a:$artist', providerId: 'custom_api', providerArtistId: artist, name: artist),
    ],
    album: Album(id: 'al:$title', providerId: 'custom_api', providerAlbumId: title, title: 'Single'),
    duration: const Duration(minutes: 3),
    explicit: false,
    mediaType: MediaType.audio,
    isStreamable: true,
    isDownloadable: true,
    hasLyrics: false,
    qualityOptions: const <AudioQuality>[AudioQuality.high],
    commercialUseAllowed: false,
    backgroundPlaybackAllowed: true,
    license: 'x',
    attributionRequired: false,
    extra: <String, dynamic>{'language': lang},
  );
}

void main() {
  final Set<String> wants = LanguageFilter.parseWants('marathi,hindi');

  test('keeps wanted languages, drops other explicit languages', () {
    expect(LanguageFilter.trackMatches(_t('a', lang: 'marathi'), wants), isTrue);
    expect(LanguageFilter.trackMatches(_t('a', lang: 'hindi'), wants), isTrue);
    expect(LanguageFilter.trackMatches(_t('a', lang: 'punjabi'), wants), isFalse);
  });

  test('unknown language is kept unless text/script says otherwise', () {
    expect(LanguageFilter.trackMatches(_t('Pyar Ke Pal'), wants), isTrue);
    expect(LanguageFilter.trackMatches(_t('Top 50 Punjabi Hits'), wants), isFalse);
    expect(LanguageFilter.trackMatches(_t('ਸੋਹਣੀ ਗੱਲ'), wants), isFalse);
    expect(LanguageFilter.trackMatches(_t('Marathi Hindi Mashup'), wants), isTrue);
  });

  test('csv normalisation is order independent', () {
    expect(LanguageFilter.normalizeCsv('Marathi, hindi'),
        LanguageFilter.normalizeCsv('hindi,marathi'));
    expect(LanguageFilter.parseWants('all'), isEmpty);
  });
}
