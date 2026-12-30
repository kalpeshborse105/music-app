import 'package:flutter_test/flutter_test.dart';
import 'package:kalpkrut_beats/core/cache/cache_store.dart';
import 'package:kalpkrut_beats/core/config/app_config.dart';
import 'package:kalpkrut_beats/core/network/api_client.dart';
import 'package:kalpkrut_beats/domain/models/mixed_release.dart';
import 'package:kalpkrut_beats/domain/providers/custom_api_provider.dart';

void main() {
  group('AppConfig API URL validation', () {
    test('rejects obsolete Render host and accepts new live API URL', () {
      expect(
        AppConfig.isObsoleteCustomApiUrl('https://music-api-tq5i.onrender.com'),
        isTrue,
      );
      expect(
        AppConfig.isValidCustomApiUrl('https://music-api-tq5i.onrender.com'),
        isFalse,
      );
      expect(
        AppConfig.isValidCustomApiUrl(
          'https://kalpkrut-beats-music-api.onrender.com/',
        ),
        isTrue,
      );
      expect(AppConfig.isValidCustomApiUrl(''), isFalse);
      expect(AppConfig.isValidCustomApiUrl('ftp://example.com'), isFalse);
    });

    test('loadFromEnv ignores obsolete CUSTOM_API_URL', () {
      final String previous = AppConfig.customApiUrl;
      AppConfig.loadFromEnv(<String, String>{
        'CUSTOM_API_URL': 'https://music-api-tq5i.onrender.com',
      });
      expect(AppConfig.customApiUrl, equals(previous));
    });
  });

  group('CustomApiProvider.mapMixedRelease', () {
    late CustomApiProvider provider;

    setUp(() {
      provider = CustomApiProvider(api: ApiClient(), cache: CacheStore());
    });

    test('excludes playlists from New Releases', () {
      final MixedRelease? res = provider.mapMixedRelease(<String, dynamic>{
        'type': 'playlist',
        'id': '158223987',
        'title': 'Chill Maaro',
        'artwork_url': 'https://example.com/p.jpg',
        'language': 'hindi',
      });
      expect(res, isNull);
    });

    test('maps album with real album id', () {
      final MixedRelease? res = provider.mapMixedRelease(<String, dynamic>{
        'type': 'album',
        'id': '85451087',
        'token': 'eMJwJxdR,9I_',
        'title': 'KING',
        'artist': 'Sachin-Jigar',
        'artwork_url': 'https://example.com/a.jpg',
        'language': 'hindi',
      });
      expect(res, isNotNull);
      expect(res!.kind, MixedReleaseKind.album);
      expect(res.album!.providerAlbumId, '85451087');
      expect(res.album!.id, 'custom_api:album:85451087');
    });

    test('maps song preserving real album_id', () {
      final MixedRelease? res = provider.mapMixedRelease(<String, dynamic>{
        'type': 'song',
        'id': 'Dychwz8J',
        'title': 'Wo Ladki',
        'artist': 'Arijit Singh',
        'album': 'KING',
        'album_id': '85720131',
        'album_token': 'C9liEsQt30o_',
        'artwork_url': 'https://example.com/s.jpg',
        'language': 'hindi',
      });
      expect(res, isNotNull);
      expect(res!.kind, MixedReleaseKind.song);
      expect(res.track!.providerTrackId, 'Dychwz8J');
      expect(res.track!.album!.providerAlbumId, '85720131');
      expect(res.track!.extra['album_token'], 'C9liEsQt30o_');
    });
  });
}
