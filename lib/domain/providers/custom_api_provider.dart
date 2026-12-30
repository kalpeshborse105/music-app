import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../core/config/app_config.dart';
import '../../core/errors/app_exception.dart';
import '../../data/services/remote_config_service.dart';
import '../../data/services/supabase_service.dart';
import '../models/album.dart';
import '../models/artist.dart';
import '../models/audio_quality.dart';
import '../models/genre.dart';
import '../models/lyrics.dart';
import '../models/media_type.dart';
import '../models/mixed_release.dart';
import '../models/paged_result.dart';
import '../models/playlist.dart';
import '../models/provider_capabilities.dart';
import '../models/provider_status.dart';
import '../models/search_result.dart';
import '../models/stream_source.dart';
import '../models/track.dart';
import 'base_provider.dart';

/// CustomApiProvider — Connects to the user's self-hosted Python FastAPI
/// backend gateway with in-memory caching and high-concurrency streaming.
class CustomApiProvider extends BaseMusicProvider {
  CustomApiProvider({
    required super.api,
    required super.cache,
  });

  /// Upgrade JioSaavn / SaavnCDN thumbs (50x50 / 150x150) to 500x500 covers.
  static String _hiResArt(String? url) {
    if (url == null || url.trim().isEmpty) return '';
    String u = url.trim().replaceFirst('http://', 'https://');
    u = u.replaceAll(RegExp(r'\d{2,3}x\d{2,3}'), '500x500');
    return u;
  }

  @override
  String get id => 'custom_api';

  @override
  String get displayName => 'Cloud Gateway';

  @override
  ProviderStatus get status => ProviderStatus.active;

  @override
  ProviderCapabilities get capabilities => const ProviderCapabilities(
        streaming: true,
        downloading: true,
        backgroundPlayback: true,
        lyrics: false,
        playlists: false,
        favorites: true,
        radio: true,
        search: true,
        browse: true,
        recommendations: true,
        explicitContentMetadata: false,
        qualityTiers: <String>['High (320k)', 'Lossless (m4a)'],
      );

  String get _baseUrl => AppConfig.customApiUrl.replaceAll(RegExp(r'/+$'), '');

  @override
  Future<void> initialize() async {}

  @override
  Future<void> dispose() async {}

  @override
  Future<bool> isAvailable() async {
    if (_baseUrl.isEmpty) {
      debugPrint('[CustomApiProvider] isAvailable=false (empty base URL)');
      return false;
    }
    Future<bool> probe(String base) async {
      final Uri uri = Uri.parse('$base/health');
      try {
        final http.Response res =
            await http.get(uri).timeout(const Duration(seconds: 10));
        debugPrint(
          '[CustomApiProvider] GET $uri → HTTP ${res.statusCode} '
          '(source=${AppConfig.customApiUrlSource})',
        );
        if (res.statusCode == 200) {
          final dynamic data = jsonDecode(res.body);
          final bool healthy = data is Map &&
              (data['status'] == 'online' || data['status'] == 'healthy');
          if (healthy) {
            await RemoteConfigService.instance.markApiUrlHealthy(base);
          } else {
            debugPrint('[CustomApiProvider] /health unexpected payload: $data');
          }
          return healthy;
        }
      } catch (e) {
        debugPrint('[CustomApiProvider] GET $uri failed: $e');
      }
      return false;
    }

    if (await probe(_baseUrl)) return true;

    // If current URL failed, check Supabase for a newer API URL once and retry.
    final bool changed =
        await RemoteConfigService.instance.refreshFromSupabase();
    if (changed && _baseUrl.isNotEmpty) {
      debugPrint('[CustomApiProvider] Retrying health check with $_baseUrl');
      return probe(_baseUrl);
    }
    return false;
  }

  @override
  Future<SearchResult> search(
    String query, {
    int offset = 0,
    int limit = 20,
    String? cursor,
    String? language,
  }) async {
    if (_baseUrl.isEmpty) {
      return SearchResult(query: query, tracks: const <Track>[]);
    }

    final int page = (offset ~/ limit) + 1;
    final Map<String, String> qp = <String, String>{
      'q': query,
      'limit': limit.toString(),
      'p': page.toString(),
    };
    if (language != null && language.trim().isNotEmpty) {
      qp['lang'] = language.trim();
    }

    try {
      // JioSaavn-style: full autocomplete bundle (albums first) + song hits.
      final Uri allUri =
          Uri.parse('$_baseUrl/api/search/all').replace(queryParameters: qp);
      final http.Response allRes =
          await http.get(allUri).timeout(const Duration(seconds: 15));
      debugPrint(
        '[CustomApiProvider] GET /api/search/all base=$_baseUrl '
        'q="$query" lang=${language ?? "all"} → HTTP ${allRes.statusCode}',
      );

      List<Track> tracks = <Track>[];
      List<Album> albums = <Album>[];
      List<Artist> artists = <Artist>[];
      List<Playlist> playlists = <Playlist>[];

      if (allRes.statusCode == 200) {
        try {
          final Map<String, dynamic> body =
              jsonDecode(allRes.body) as Map<String, dynamic>;
          final Map<String, dynamic> results =
              (body['results'] as Map<String, dynamic>?) ?? <String, dynamic>{};

          List<dynamic> blockItems(String key) {
            final dynamic block = results[key];
            if (block is Map && block['items'] is List) {
              return block['items'] as List<dynamic>;
            }
            return <dynamic>[];
          }

          // Prefer dedicated album entities from autocomplete / search.
          for (final dynamic raw in blockItems('albums')) {
            if (raw is! Map) continue;
            final Map<String, dynamic> m = Map<String, dynamic>.from(raw);
            final Album? al = _mapAlbumEntity(m);
            if (al != null) albums.add(al);
          }
          for (final dynamic raw in blockItems('artists')) {
            if (raw is! Map) continue;
            final Artist? a =
                _mapArtistEntity(Map<String, dynamic>.from(raw));
            if (a != null) artists.add(a);
          }
          for (final dynamic raw in blockItems('playlists')) {
            if (raw is! Map) continue;
            final Playlist? p =
                _mapPlaylistEntity(Map<String, dynamic>.from(raw));
            if (p != null) playlists.add(p);
          }
          for (final dynamic raw in blockItems('songs')) {
            if (raw is! Map) continue;
            tracks.add(_mapTrack(Map<String, dynamic>.from(raw)));
          }
          // topquery often mirrors the best album/song match — put albums ahead.
          for (final dynamic raw in blockItems('topquery')) {
            if (raw is! Map) continue;
            final Map<String, dynamic> m = Map<String, dynamic>.from(raw);
            final String t = (m['type'] ?? '').toString().toLowerCase();
            if (t == 'album') {
              final Album? al = _mapAlbumEntity(m);
              if (al != null &&
                  !albums.any((Album a) => a.id == al.id || a.title == al.title)) {
                albums.insert(0, al);
              }
            }
          }
        } catch (parseErr) {
          debugPrint(
            '[CustomApiProvider] /api/search/all parse error: $parseErr',
          );
        }
      }

      // Fallback / fill songs from classic search endpoint.
      if (tracks.isEmpty || offset > 0) {
        final Uri uri =
            Uri.parse('$_baseUrl/api/search').replace(queryParameters: qp);
        final http.Response res =
            await http.get(uri).timeout(const Duration(seconds: 15));
        debugPrint(
          '[CustomApiProvider] GET /api/search base=$_baseUrl '
          'q="$query" lang=${language ?? "all"} → HTTP ${res.statusCode}',
        );
        if (res.statusCode == 200) {
          try {
            final Map<String, dynamic> body =
                jsonDecode(res.body) as Map<String, dynamic>;
            final List<dynamic> rawTracks =
                (body['tracks'] as List<dynamic>?) ?? <dynamic>[];
            final List<Track> more = rawTracks
                .whereType<Map>()
                .map((Map item) => _mapTrack(Map<String, dynamic>.from(item)))
                .toList();
            if (offset > 0) {
              tracks = more;
            } else if (tracks.isEmpty) {
              tracks = more;
            }
          } catch (parseErr) {
            debugPrint('[CustomApiProvider] /api/search parse error: $parseErr');
          }
        }
      }

      debugPrint(
        '[CustomApiProvider] search("$query") results: '
        'tracks=${tracks.length} albums=${albums.length} '
        'artists=${artists.length} playlists=${playlists.length}',
      );

      // Enrich albums/artists from tracks if autocomplete was thin.
      if (albums.isEmpty || artists.isEmpty) {
        final Map<String, Artist> artistMap = <String, Artist>{
          for (final Artist a in artists)
            a.name.trim().toLowerCase(): a,
        };
        final Map<String, Album> albumMap = <String, Album>{
          for (final Album a in albums)
            a.title.trim().toLowerCase(): a,
        };
        for (final Track t in tracks) {
          for (final Artist a in t.artists) {
            final String key = a.name.trim().toLowerCase();
            if (key.isNotEmpty) artistMap.putIfAbsent(key, () => a);
          }
          if (t.album != null && t.album!.title.trim().isNotEmpty) {
            final String key = t.album!.title.trim().toLowerCase();
            albumMap.putIfAbsent(key, () => t.album!);
          }
        }
        if (artists.isEmpty) artists = artistMap.values.toList();
        if (albums.isEmpty) albums = albumMap.values.toList();
      }

      return SearchResult(
        query: query,
        tracks: tracks,
        artists: artists,
        albums: albums,
        playlists: playlists,
      );
    } catch (e) {
      debugPrint('[CustomApiProvider] Search error: $e');
      return SearchResult(query: query, tracks: const <Track>[]);
    }
  }

  Album? _mapAlbumEntity(Map<String, dynamic> m) {
    final String id = (m['id'] ?? m['albumid'] ?? m['token'] ?? '').toString();
    final String title = (m['title'] ?? m['name'] ?? '').toString().trim();
    if (title.isEmpty) return null;
    final String image = (m['image'] ?? m['artwork_url'] ?? '').toString();
    return Album(
      id: id.isNotEmpty ? 'custom_api:album:$id' : 'custom_api:album:$title',
      providerId: 'custom_api',
      providerAlbumId: id.isNotEmpty ? id : title,
      title: title,
      artworkUrl: image.isEmpty ? null : image,
      artists: const <Artist>[],
    );
  }

  Artist? _mapArtistEntity(Map<String, dynamic> m) {
    final String id = (m['id'] ?? m['token'] ?? '').toString();
    final String name = (m['title'] ?? m['name'] ?? '').toString().trim();
    if (name.isEmpty) return null;
    final String image = (m['image'] ?? m['artwork_url'] ?? '').toString();
    return Artist(
      id: id.isNotEmpty ? 'custom_api:artist:$id' : 'custom_api:artist:$name',
      providerId: 'custom_api',
      providerArtistId: id.isNotEmpty ? id : name,
      name: name,
      imageUrl: image.isEmpty ? null : image,
    );
  }

  Playlist? _mapPlaylistEntity(Map<String, dynamic> m) {
    final String id = (m['id'] ?? m['token'] ?? '').toString();
    final String title = (m['title'] ?? m['name'] ?? '').toString().trim();
    if (title.isEmpty) return null;
    final String image = (m['image'] ?? m['artwork_url'] ?? '').toString();
    return Playlist(
      id: id.isNotEmpty ? 'custom_api:playlist:$id' : 'custom_api:playlist:$title',
      providerId: 'custom_api',
      title: title,
      artworkUrl: image.isEmpty ? null : image,
      source: PlaylistSource.provider,
    );
  }

  @override
  Future<StreamSource> getStream(Track track, {AudioQuality quality = AudioQuality.auto}) async {
    final String trackId = track.providerTrackId.isNotEmpty
        ? track.providerTrackId
        : (track.id.contains(':') ? track.id.split(':').last : track.id);

    final dynamic direct = track.extra['stream_url'] ??
        track.extra['streamUrl'] ??
        track.extra['download_url'];
    if (direct is String &&
        (direct.startsWith('https://') || direct.startsWith('http://'))) {
      return StreamSource(
        url: direct,
        codec: 'mp4',
        bitrateKbps: 320,
        qualityTier: 'Lossless',
        supportsSeek: true,
      );
    }

    if (_baseUrl.isEmpty) {
      throw ProviderException(id, message: 'Custom API base URL is not configured');
    }

    // Direct proxy stream endpoint for zero-block playback across all networks
    return StreamSource(
      url: '$_baseUrl/api/play/$trackId',
      codec: 'mp4',
      bitrateKbps: 320,
      qualityTier: 'Lossless',
      supportsSeek: true,
    );
  }

  @override
  Future<Track> getTrack(String trackId) async {
    final String cleanId = trackId.contains(':') ? trackId.split(':').last : trackId;
    final Uri uri = Uri.parse('$_baseUrl/api/track/$cleanId');

    try {
      final http.Response res = await http.get(uri).timeout(const Duration(seconds: 10));
      if (res.statusCode == 200) {
        final Map<String, dynamic> data = jsonDecode(res.body) as Map<String, dynamic>;
        return _mapTrack(data);
      }
    } catch (_) {}

    throw ProviderException(id, message: 'Track $trackId not found on gateway');
  }

  @override
  Future<PagedResult<Track>> getTrending({int offset = 0, int limit = 20, String? language}) async {
    if (_baseUrl.isEmpty) {
      return const PagedResult<Track>(items: <Track>[], total: 0);
    }

    final int page = (offset ~/ limit) + 1;
    final Map<String, String> queryParams = <String, String>{
      'limit': limit.toString(),
      'p': page.toString(),
    };
    if (language != null && language.isNotEmpty && language.toLowerCase() != 'all') {
      queryParams['lang'] = language.toLowerCase();
    }

    final Uri uri = Uri.parse('$_baseUrl/api/trending').replace(
      queryParameters: queryParams,
    );

    try {
      final http.Response res = await http.get(uri).timeout(const Duration(seconds: 15));
      debugPrint(
        '[CustomApiProvider] GET /api/trending base=$_baseUrl '
        'lang=${language ?? "all"} p=$page → HTTP ${res.statusCode}',
      );
      if (res.statusCode == 200) {
        final Map<String, dynamic> body = jsonDecode(res.body) as Map<String, dynamic>;
        final List<dynamic> rawTracks = (body['tracks'] as List<dynamic>?) ?? <dynamic>[];
        final List<Track> tracks = rawTracks
            .whereType<Map>()
            .map((Map item) => _mapTrack(Map<String, dynamic>.from(item)))
            .toList();
        debugPrint('[CustomApiProvider] getTrending count=${tracks.length}');
        // Respect the backend's has_more and real pool_size; never default to 1000
        final bool hasMore = (body['has_more'] as bool?) ?? rawTracks.isNotEmpty;
        final int total = (body['total'] as num?)?.toInt() ??
            (body['pool_size'] as num?)?.toInt() ??
            (hasMore ? (offset + tracks.length + 1) : (offset + tracks.length));
        return PagedResult<Track>(items: tracks, total: total, hasMore: hasMore);
      } else {
        debugPrint('[CustomApiProvider] getTrending HTTP ${res.statusCode} for $uri');
      }
    } catch (e) {
      debugPrint('[CustomApiProvider] getTrending error ($uri): $e');
    }

    return const PagedResult<Track>(items: <Track>[], total: 0);
  }

  @override
  Future<PagedResult<Track>> getNewReleases({int offset = 0, int limit = 20, String? language}) async {
    if (_baseUrl.isEmpty) {
      return const PagedResult<Track>(items: <Track>[], total: 0);
    }

    final int page = (offset ~/ limit) + 1;
    final Map<String, String> queryParams = <String, String>{
      'limit': limit.toString(),
      'p': page.toString(),
    };
    if (language != null && language.isNotEmpty && language.toLowerCase() != 'all') {
      queryParams['lang'] = language.toLowerCase();
    }

    final Uri uri = Uri.parse('$_baseUrl/api/new-releases').replace(
      queryParameters: queryParams,
    );

    try {
      final http.Response res = await http.get(uri).timeout(const Duration(seconds: 20));
      debugPrint(
        '[CustomApiProvider] GET /api/new-releases base=$_baseUrl '
        'lang=${language ?? "all"} p=$page → HTTP ${res.statusCode}',
      );
      if (res.statusCode == 200) {
        final Map<String, dynamic> body = jsonDecode(res.body) as Map<String, dynamic>;
        final List<dynamic> rawTracks = (body['tracks'] as List<dynamic>?) ?? <dynamic>[];
        // DO NOT fall back to getTrending. If tracks are empty, return an honest empty result.
        // The backend may return empty 'tracks' but populated 'albums' — that is truthful.
        final List<Track> tracks = rawTracks
            .whereType<Map>()
            .map((Map item) => _mapTrack(Map<String, dynamic>.from(item)))
            .toList();
        debugPrint('[CustomApiProvider] getNewReleases tracks=${tracks.length}');
        // Respect backend has_more; total is the real count of song tracks on this page
        final bool hasMore = (body['has_more'] as bool?) ?? false;
        final int total = (body['total'] as num?)?.toInt() ??
            (hasMore ? (offset + tracks.length + 1) : (offset + tracks.length));
        final bool isStale = (body['stale'] as bool?) ?? false;
        if (isStale) {
          debugPrint('[CustomApiProvider] getNewReleases: backend returned stale data '
              '(updated_at=${body["updated_at"]})');
        }
        return PagedResult<Track>(items: tracks, total: total, hasMore: hasMore);
      } else {
        debugPrint('[CustomApiProvider] getNewReleases HTTP ${res.statusCode} for $uri');
      }
    } catch (e) {
      debugPrint('[CustomApiProvider] getNewReleases error ($uri): $e');
    }

    // Return honest empty — never alias to getTrending.
    return const PagedResult<Track>(items: <Track>[], total: 0);
  }

  /// Raw rows of the JioSaavn-style mixed "New Releases" feed
  /// (songs + albums + playlists, language-wise). Returns null on failure.
  Future<List<Map<String, dynamic>>?> getNewReleasesMixedRaw({
    String? language,
    int limit = 30,
  }) async {
    if (_baseUrl.isEmpty) return null;
    final Map<String, String> qp = <String, String>{'limit': '$limit'};
    if (language != null &&
        language.isNotEmpty &&
        language.toLowerCase() != 'all') {
      qp['lang'] = language.toLowerCase();
    }
    try {
      final Uri uri = Uri.parse('$_baseUrl/api/new-releases/mixed')
          .replace(queryParameters: qp);
      final http.Response res =
          await http.get(uri).timeout(const Duration(seconds: 20));
      debugPrint(
        '[CustomApiProvider] GET /api/new-releases/mixed base=$_baseUrl '
        'lang=${language ?? "all"} → HTTP ${res.statusCode}',
      );
      if (res.statusCode != 200) return null;
      final Map<String, dynamic> body =
          jsonDecode(res.body) as Map<String, dynamic>;
      final List<Map<String, dynamic>> rows =
          ((body['items'] as List<dynamic>?) ?? <dynamic>[])
              .whereType<Map>()
              .map((Map m) => Map<String, dynamic>.from(m))
              .where((Map<String, dynamic> m) {
                final String t = (m['type']?.toString() ?? '').toLowerCase();
                // New Releases shows songs and albums only (no playlists).
                return t == 'song' || t == 'album';
              })
              .toList();
      debugPrint(
        '[CustomApiProvider] getNewReleasesMixedRaw filtered count=${rows.length}',
      );
      return rows;
    } catch (e) {
      debugPrint('[CustomApiProvider] getNewReleasesMixed error: $e');
      return null;
    }
  }

  /// Maps one raw mixed row to a card model (null when unusable or playlist).
  MixedRelease? mapMixedRelease(Map<String, dynamic> m) {
    final String type = (m['type']?.toString() ?? '').toLowerCase();
    // Explicitly exclude playlists from the New Releases shelf.
    if (type != 'song' && type != 'album') return null;
    final String rid = (m['id'] ?? m['album_id'] ?? m['token'] ?? '')
        .toString()
        .trim();
    final String title = (m['title']?.toString() ?? m['name']?.toString() ?? '')
        .trim();
    if (rid.isEmpty || title.isEmpty) return null;
    final String art = _hiResArt(
      m['artwork_url'] as String? ?? m['image'] as String?,
    );
    final String lang = (m['language']?.toString() ?? '').toLowerCase();
    final String artist = (m['artist']?.toString() ?? '').trim();
    switch (type) {
      case 'song':
        final Track t = _mapTrack(m);
        return MixedRelease(
          kind: MixedReleaseKind.song,
          id: rid,
          title: title,
          subtitle: artist.isNotEmpty ? artist : 'Single',
          language: lang,
          artworkUrl: art.isEmpty ? null : art,
          track: t,
        );
      case 'album':
        return MixedRelease(
          kind: MixedReleaseKind.album,
          id: rid,
          title: title,
          subtitle: artist.isNotEmpty ? 'Album · $artist' : 'Album',
          language: lang,
          artworkUrl: art.isEmpty ? null : art,
          album: Album(
            id: 'custom_api:album:$rid',
            providerId: id,
            providerAlbumId: rid,
            title: title,
            artists: artist.isEmpty
                ? const <Artist>[]
                : <Artist>[
                    Artist(
                      id: 'custom_api:artist:$artist',
                      providerId: id,
                      providerArtistId: artist,
                      name: artist,
                    ),
                  ],
            artworkUrl: art.isEmpty ? null : art,
            year: int.tryParse(m['year']?.toString() ?? ''),
          ),
        );
    }
    return null;
  }

  /// Returns JioSaavn recommendations for a seed track.
  /// Uses the backend's /api/related endpoint which calls reco.getreco.
  /// Requires a seed track ID; without one, returns an honest empty list.
  /// This is NOT a trending alias — it is a real per-song recommendation call.
  @override
  Future<PagedResult<Track>> getRecommendations({int offset = 0, int limit = 20, String? language}) async {
    // getRecommendations without a seed track ID cannot produce meaningful results.
    // Return empty — do not silently alias to generic trending.
    // Callers with a specific seed track should use getRadio(track) instead,
    // which calls /api/related with the track id, title and artist.
    debugPrint('[CustomApiProvider] getRecommendations called without seed — returning empty. '
        'Use getRadio(track) for per-song JioSaavn recommendations.');
    return const PagedResult<Track>(items: <Track>[], total: 0, hasMore: false);
  }

  Track _mapTrack(Map<String, dynamic> item) {
    final String trackId = item['id'] as String? ?? '';
    final String title = item['title'] as String? ?? 'Unknown Title';
    final String artistName = item['artist'] as String? ?? 'Unknown Artist';
    int durationMs = 0;
    final dynamic rawDurMs = item['duration_ms'] ?? item['durationMs'];
    final dynamic rawDur = item['duration'];
    if (rawDurMs != null) {
      durationMs = (rawDurMs is num) ? rawDurMs.toInt() : (int.tryParse(rawDurMs.toString()) ?? 0);
    }
    if (durationMs <= 0 && rawDur != null) {
      final double s = (rawDur is num) ? rawDur.toDouble() : (double.tryParse(rawDur.toString()) ?? 0.0);
      durationMs = s > 10000 ? s.round() : (s * 1000).round();
    }
    final String artworkUrl = _hiResArt(
      item['artwork_url'] as String? ?? item['image'] as String?,
    );

    return Track(
      id: 'custom_api:track:$trackId',
      providerId: id,
      providerTrackId: trackId,
      title: title,
      artists: <Artist>[
        Artist(
          id: 'custom_api:artist:$artistName',
          providerId: id,
          providerArtistId: artistName,
          name: artistName,
        ),
      ],
      album: () {
        // Use the REAL album id (not the track id) so tapping an album card
        // loads that album's tracks instead of "No tracks available".
        final String albumId = (item['album_id']?.toString() ?? '').trim();
        final String albumKey = albumId.isNotEmpty ? albumId : trackId;
        return Album(
          id: 'custom_api:album:$albumKey',
          providerId: id,
          providerAlbumId: albumKey,
          title: item['album'] as String? ?? 'Single',
          artists: artistName.isEmpty
              ? const <Artist>[]
              : <Artist>[
                  Artist(
                    id: 'custom_api:artist:$artistName',
                    providerId: id,
                    providerArtistId: artistName,
                    name: artistName,
                  ),
                ],
          artworkUrl: artworkUrl.isEmpty ? null : artworkUrl,
        );
      }(),
      duration: Duration(milliseconds: durationMs),
      artworkUrl: artworkUrl.isEmpty ? null : artworkUrl,
      explicit: false,
      mediaType: MediaType.audio,
      isStreamable: true,
      isDownloadable: true,
      hasLyrics: false,
      qualityOptions: const <AudioQuality>[AudioQuality.high, AudioQuality.veryHigh],
      commercialUseAllowed: false,
      backgroundPlaybackAllowed: true,
      license: 'Cloud Gateway Stream',
      attributionRequired: false,
      extra: <String, dynamic>{
        'language': item['language'] ?? '',
        'year': item['year'] ?? '',
        'album': item['album'] ?? '',
        if (item['album_id'] != null) 'album_id': item['album_id'].toString(),
        if (item['album_token'] != null)
          'album_token': item['album_token'].toString(),
        if (item['token'] != null) 'token': item['token'].toString(),
        'play_count': item['play_count'] ?? 0,
        if (item['stream_url'] != null) 'stream_url': item['stream_url'],
        if (item['download_url'] != null) 'download_url': item['download_url'],
      },
    );
  }

  /// Direct track listing for an album
  Future<List<Track>> getAlbumTracks(String albumId) async {
    final String cleanId = albumId.replaceFirst('custom_api:album:', '');
    if (_baseUrl.isEmpty) return <Track>[];
    try {
      final Uri uri = Uri.parse('$_baseUrl/api/album/$cleanId');
      final http.Response res = await http.get(uri).timeout(const Duration(seconds: 15));
      debugPrint(
        '[CustomApiProvider] GET /api/album/$cleanId base=$_baseUrl → HTTP ${res.statusCode}',
      );
      if (res.statusCode == 200) {
        final Map<String, dynamic> body = jsonDecode(res.body) as Map<String, dynamic>;
        final List<dynamic> rawTracks = (body['tracks'] as List<dynamic>?) ?? <dynamic>[];
        final List<Track> tracks = rawTracks
            .whereType<Map>()
            .map((Map m) => _mapTrack(Map<String, dynamic>.from(m)))
            .toList();
        debugPrint('[CustomApiProvider] getAlbumTracks($cleanId) count=${tracks.length}');
        return tracks;
      }
    } catch (e) {
      debugPrint('[CustomApiProvider] getAlbumTracks($cleanId) error: $e');
    }
    return <Track>[];
  }

  @override
  Future<Album> getAlbum(String albumId) async {
    final String cleanId = albumId.replaceFirst('custom_api:album:', '');
    if (_baseUrl.isEmpty) {
      throw ProviderException(id, message: 'Custom API base URL is not configured.');
    }
    try {
      final Uri uri = Uri.parse('$_baseUrl/api/album/$cleanId');
      final http.Response res = await http.get(uri).timeout(const Duration(seconds: 15));
      debugPrint(
        '[CustomApiProvider] getAlbum /api/album/$cleanId base=$_baseUrl → HTTP ${res.statusCode}',
      );
      if (res.statusCode == 200) {
        final Map<String, dynamic> body = jsonDecode(res.body) as Map<String, dynamic>;
        final List<dynamic> rawTracks = (body['tracks'] as List<dynamic>?) ?? <dynamic>[];
        final List<Track> tracks = rawTracks
            .whereType<Map>()
            .map((Map m) => _mapTrack(Map<String, dynamic>.from(m)))
            .toList();
        return Album(
          id: 'custom_api:album:$cleanId',
          providerId: id,
          providerAlbumId: cleanId,
          title: body['title'] as String? ?? 'Album',
          artists: <Artist>[
            Artist(
              id: 'custom_api:artist:${body['primary_artist'] ?? body['artist'] ?? ''}',
              providerId: id,
              providerArtistId: body['primary_artist'] as String? ?? '',
              name: body['primary_artist'] as String? ?? body['artist'] as String? ?? 'Various Artists',
            ),
          ],
          artworkUrl: body['artwork_url'] as String? ?? body['image'] as String?,
          year: int.tryParse('${body['year']}'),
          trackCount: tracks.length,
        );
      }
    } catch (e) {
      debugPrint('[CustomApiProvider] getAlbum($cleanId) error: $e');
    }
    throw ProviderException(id, message: 'Album not found or provider unavailable.');
  }

  @override
  Future<Artist> getArtist(String artistId) async {
    final String cleanId = artistId.replaceFirst('custom_api:artist:', '');
    if (_baseUrl.isEmpty) {
      throw ProviderException(id, message: 'Custom API base URL is not configured.');
    }
    try {
      final Uri uri = Uri.parse('$_baseUrl/api/artist/$cleanId');
      final http.Response res = await http.get(uri).timeout(const Duration(seconds: 15));
      if (res.statusCode == 200) {
        final Map<String, dynamic> body = jsonDecode(res.body) as Map<String, dynamic>;
        return Artist(
          id: 'custom_api:artist:$cleanId',
          providerId: id,
          providerArtistId: cleanId,
          name: body['name'] as String? ?? cleanId,
          imageUrl: body['image'] as String? ?? body['artwork_url'] as String?,
        );
      }
    } catch (e) {
      debugPrint('[CustomApiProvider] getArtist error: $e');
    }
    throw ProviderException(id, message: 'Artist not found or provider unavailable.');
  }

  @override
  Future<Playlist> getPlaylist(String playlistId) async {
    final String cleanId = playlistId.replaceFirst('custom_api:playlist:', '');
    if (_baseUrl.isEmpty) {
      throw ProviderException(id, message: 'Custom API base URL is not configured.');
    }
    try {
      final Uri uri = Uri.parse('$_baseUrl/api/playlist/$cleanId');
      final http.Response res = await http.get(uri).timeout(const Duration(seconds: 15));
      if (res.statusCode == 200) {
        final Map<String, dynamic> body = jsonDecode(res.body) as Map<String, dynamic>;
        final List<dynamic> rawTracks = (body['tracks'] as List<dynamic>?) ?? <dynamic>[];
        final List<Track> tracks = rawTracks
            .whereType<Map<String, dynamic>>()
            .map((Map<String, dynamic> m) => _mapTrack(m))
            .toList();
        return Playlist(
          id: 'custom_api:playlist:$cleanId',
          title: body['title'] as String? ?? 'Playlist',
          description: body['subtitle'] as String? ?? body['description'] as String?,
          artworkUrl: body['artwork_url'] as String? ?? body['image'] as String?,
          source: PlaylistSource.provider,
          providerId: id,
          tracks: tracks,
          trackCount: tracks.length,
        );
      }
    } catch (e) {
      debugPrint('[CustomApiProvider] getPlaylist error: $e');
    }
    throw ProviderException(id, message: 'Playlist not found or provider unavailable.');
  }

  // ─── Catalogue Management API ──────────────────────────────────────────────
  Future<List<Map<String, dynamic>>> getCatalogSections({
    bool includeDisabled = false,
    String? lang,
    String? group,
    bool refresh = false,
    bool lite = false,
  }) async {
    if (_baseUrl.isEmpty) return <Map<String, dynamic>>[];
    try {
      final Map<String, String> queryParams = <String, String>{};
      if (includeDisabled) queryParams['include_disabled'] = 'true';
      if (lang != null && lang.isNotEmpty && lang.toLowerCase() != 'all') {
        queryParams['lang'] = lang;
      }
      if (group != null && group.isNotEmpty) queryParams['group'] = group;
      if (refresh) queryParams['refresh'] = '1';
      if (lite) queryParams['lite'] = '1';

      final Uri uri = Uri.parse('$_baseUrl/api/catalog/sections').replace(
        queryParameters: queryParams.isNotEmpty ? queryParams : null,
      );
      final http.Response res = await http.get(
        uri,
        headers: _buildHeaders(),
      ).timeout(Duration(
        seconds: refresh
            ? 45
            : (includeDisabled ? 25 : (lite ? 20 : 12)),
      ));
      if (res.statusCode == 200) {
        final dynamic data = jsonDecode(res.body);
        if (data is Map && data['sections'] is List) {
          return (data['sections'] as List<dynamic>)
              .whereType<Map>()
              .map((Map m) => Map<String, dynamic>.from(m))
              .toList();
        }
      }
    } catch (e) {
      debugPrint('[CustomApiProvider] getCatalogSections error: $e');
    }
    return <Map<String, dynamic>>[];
  }

  Future<Map<String, dynamic>> previewCatalogUrl(String url) async {
    if (_baseUrl.isEmpty) return <String, dynamic>{'valid': false, 'error': 'Base URL not configured'};
    try {
      final Uri uri = Uri.parse('$_baseUrl/api/catalog/preview');
      final http.Response res = await http.post(
        uri,
        headers: <String, String>{'Content-Type': 'application/json'},
        body: jsonEncode(<String, dynamic>{'url': url}),
      ).timeout(const Duration(seconds: 10));
      return jsonDecode(res.body) as Map<String, dynamic>;
    } catch (e) {
      return <String, dynamic>{'valid': false, 'error': e.toString()};
    }
  }

  /// Admin mutations use the signed-in Supabase JWT (Bearer).
  /// Never ship a private admin secret or service-role key in APK/Web.
  /// Optional `--dart-define=ADMIN_API_KEY=...` is CI-only (empty by default).
  Map<String, String> _buildHeaders() {
    final Map<String, String> headers = <String, String>{
      'Content-Type': 'application/json',
    };
    const String buildAdminKey = String.fromEnvironment(
      'ADMIN_API_KEY',
      defaultValue: '',
    );
    if (buildAdminKey.isNotEmpty) {
      headers['X-Admin-Key'] = buildAdminKey;
    }
    try {
      final String? token = SupabaseService().currentSession?.accessToken;
      if (token != null && token.isNotEmpty) {
        headers['Authorization'] = 'Bearer $token';
      }
    } catch (_) {}
    return headers;
  }

  Future<Map<String, dynamic>> createCatalogSection(Map<String, dynamic> data) async {
    final Uri uri = Uri.parse('$_baseUrl/api/catalog/sections');
    final http.Response res = await http.post(
      uri,
      headers: _buildHeaders(),
      body: jsonEncode(data),
    ).timeout(const Duration(seconds: 35));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      String msg = 'Failed to create section (${res.statusCode})';
      try {
        final dynamic b = jsonDecode(res.body);
        if (b is Map && b['error'] != null) msg = b['error'].toString();
      } catch (_) {}
      throw ProviderException('custom_api', message: msg);
    }
    final dynamic body = jsonDecode(res.body);
    if (body is Map<String, dynamic>) return body;
    throw const ProviderException('custom_api', message: 'Invalid response format from catalogue server');
  }

  Future<Map<String, dynamic>> updateCatalogSection(String key, Map<String, dynamic> data) async {
    final Uri uri = Uri.parse('$_baseUrl/api/catalog/sections/$key');
    final http.Response res = await http.put(
      uri,
      headers: _buildHeaders(),
      body: jsonEncode(data),
    ).timeout(const Duration(seconds: 35));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      String msg = 'Failed to update section (${res.statusCode})';
      try {
        final dynamic b = jsonDecode(res.body);
        if (b is Map && b['error'] != null) msg = b['error'].toString();
      } catch (_) {}
      throw ProviderException('custom_api', message: msg);
    }
    final dynamic body = jsonDecode(res.body);
    if (body is Map<String, dynamic>) return body;
    throw const ProviderException('custom_api', message: 'Invalid response format from catalogue server');
  }

  Future<Map<String, dynamic>> resolveTrack(String urlOrId) async {
    final Uri uri = Uri.parse('$_baseUrl/api/catalog/resolve_track');
    final http.Response res = await http.post(
      uri,
      headers: _buildHeaders(),
      body: jsonEncode(<String, dynamic>{
        'url': urlOrId.startsWith('http') ? urlOrId : null,
        'song_id': !urlOrId.startsWith('http') ? urlOrId : null,
      }),
    ).timeout(const Duration(seconds: 25));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      String msg = 'Failed to resolve track (${res.statusCode})';
      try {
        final dynamic b = jsonDecode(res.body);
        if (b is Map && b['error'] != null) msg = b['error'].toString();
      } catch (_) {}
      throw ProviderException('custom_api', message: msg);
    }
    final dynamic body = jsonDecode(res.body);
    if (body is Map<String, dynamic>) return body;
    throw const ProviderException('custom_api', message: 'Invalid response format from resolve_track');
  }

  Future<bool> deleteCatalogSection(String key) async {
    final String encodedKey = Uri.encodeComponent(key);
    final Uri uri = Uri.parse('$_baseUrl/api/catalog/sections/$encodedKey');
    // Keep under the old working envelope — server delete must finish quickly;
    // a 35s hang produced TimeoutException after the admin UI already changed.
    final http.Response res = await http.delete(
      uri,
      headers: _buildHeaders(),
    ).timeout(const Duration(seconds: 20));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      String msg = 'Failed to delete section (${res.statusCode})';
      try {
        final dynamic b = jsonDecode(res.body);
        if (b is Map && b['error'] != null) msg = b['error'].toString();
      } catch (_) {}
      throw ProviderException('custom_api', message: msg);
    }
    return true;
  }

  Future<bool> reorderCatalogSections(List<String> keys) async {
    final Uri uri = Uri.parse('$_baseUrl/api/catalog/sections/reorder');
    final http.Response res = await http.post(
      uri,
      headers: _buildHeaders(),
      body: jsonEncode(<String, dynamic>{'order': keys}),
    ).timeout(const Duration(seconds: 35));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      String msg = 'Failed to reorder sections (${res.statusCode})';
      try {
        final dynamic b = jsonDecode(res.body);
        if (b is Map && b['error'] != null) msg = b['error'].toString();
      } catch (_) {}
      throw ProviderException('custom_api', message: msg);
    }
    return true;
  }

  Future<bool> renameCatalogGroup(String oldName, String newName) async {
    final Uri uri = Uri.parse('$_baseUrl/api/catalog/groups/rename');
    final http.Response res = await http.post(
      uri,
      headers: _buildHeaders(),
      body: jsonEncode(<String, dynamic>{
        'old_name': oldName,
        'new_name': newName,
      }),
    ).timeout(const Duration(seconds: 35));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      String msg = 'Failed to rename group (${res.statusCode})';
      try {
        final dynamic b = jsonDecode(res.body);
        if (b is Map && b['error'] != null) msg = b['error'].toString();
      } catch (_) {}
      throw ProviderException('custom_api', message: msg);
    }
    return true;
  }

  Future<Map<String, dynamic>> toggleCatalogSection(String key) async {
    final Uri uri = Uri.parse('$_baseUrl/api/catalog/sections/$key/toggle');
    final http.Response res = await http.post(
      uri,
      headers: _buildHeaders(),
    ).timeout(const Duration(seconds: 35));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      String msg = 'Failed to toggle section (${res.statusCode})';
      try {
        final dynamic b = jsonDecode(res.body);
        if (b is Map && b['error'] != null) msg = b['error'].toString();
      } catch (_) {}
      throw ProviderException('custom_api', message: msg);
    }
    final dynamic body = jsonDecode(res.body);
    if (body is Map<String, dynamic>) return body;
    throw const ProviderException('custom_api', message: 'Invalid response format from catalogue server');
  }

  /// Fast detail GET — uses server song cache (no full Jio re-resolve).
  Future<Map<String, dynamic>?> getCatalogSectionDetail(
    String key, {
    String? lang,
  }) async {
    if (_baseUrl.isEmpty || key.trim().isEmpty) return null;
    try {
      final String encodedKey = Uri.encodeComponent(key);
      final Map<String, String> query = <String, String>{};
      if (lang != null && lang.isNotEmpty && lang.toLowerCase() != 'all') {
        query['lang'] = lang;
      }
      final Uri uri = Uri.parse('$_baseUrl/api/catalog/sections/$encodedKey')
          .replace(queryParameters: query.isEmpty ? null : query);
      final http.Response res = await http.get(
        uri,
        headers: _buildHeaders(),
      ).timeout(const Duration(seconds: 20));
      if (res.statusCode < 200 || res.statusCode >= 300) return null;
      final dynamic body = jsonDecode(res.body);
      if (body is Map) {
        final Map<String, dynamic> map = Map<String, dynamic>.from(body);
        // Detail endpoint returns the section object at the root (ok()).
        if (map.containsKey('key') ||
            map.containsKey('display_title') ||
            map.containsKey('items')) {
          return map;
        }
        final dynamic data = map['data'] ?? map['section'];
        if (data is Map) return Map<String, dynamic>.from(data);
      }
      return null;
    } catch (e) {
      debugPrint('[CustomApiProvider] getCatalogSectionDetail error: $e');
      return null;
    }
  }

  Future<Map<String, dynamic>> refreshCatalogSection(String key) async {
    final String encodedKey = Uri.encodeComponent(key);
    final Uri uri = Uri.parse('$_baseUrl/api/catalog/sections/$encodedKey/refresh');
    final http.Response res = await http.post(
      uri,
      headers: _buildHeaders(),
    ).timeout(const Duration(seconds: 90));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      String msg = 'Failed to refresh section (${res.statusCode})';
      try {
        final dynamic b = jsonDecode(res.body);
        if (b is Map && b['error'] != null) msg = b['error'].toString();
      } catch (_) {}
      throw ProviderException('custom_api', message: msg);
    }
    final dynamic body = jsonDecode(res.body);
    if (body is Map<String, dynamic>) return body;
    throw const ProviderException('custom_api', message: 'Invalid response format from refresh endpoint');
  }

  Future<Map<String, dynamic>> refreshAllCatalogSectionsSummary() async {
    final Uri uri = Uri.parse('$_baseUrl/api/catalog/sections/refresh-all');
    final http.Response res = await http.post(
      uri,
      headers: _buildHeaders(),
    ).timeout(const Duration(seconds: 45));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      String msg = 'Failed to refresh all sections (${res.statusCode})';
      try {
        final dynamic b = jsonDecode(res.body);
        if (b is Map && b['error'] != null) msg = b['error'].toString();
      } catch (_) {}
      throw ProviderException('custom_api', message: msg);
    }
    final dynamic body = jsonDecode(res.body);
    if (body is Map<String, dynamic>) {
      return body;
    }
    return <String, dynamic>{'sections': body};
  }

  Future<List<Map<String, dynamic>>> refreshAllCatalogSections() async {
    final Map<String, dynamic> summary = await refreshAllCatalogSectionsSummary();
    final dynamic sections = summary['sections'];
    if (sections is List) {
      return sections
          .whereType<Map>()
          .map((Map m) => Map<String, dynamic>.from(m))
          .toList();
    }
    return <Map<String, dynamic>>[];
  }

  Future<List<Map<String, dynamic>>> getHomeModules({
    String? lang,
    bool refresh = false,
  }) async {
    if (_baseUrl.isEmpty) return <Map<String, dynamic>>[];
    try {
      final Map<String, String> queryParams = <String, String>{};
      if (lang != null && lang.isNotEmpty && lang.toLowerCase() != 'all') {
        queryParams['lang'] = lang;
      }
      if (refresh) queryParams['refresh'] = '1';
      final Uri uri = Uri.parse('$_baseUrl/api/home').replace(
        queryParameters: queryParams.isNotEmpty ? queryParams : null,
      );
      final http.Response res = await http.get(
        uri,
        headers: _buildHeaders(),
      ).timeout(Duration(seconds: refresh ? 30 : 12));
      if (res.statusCode == 200) {
        final dynamic data = jsonDecode(res.body);
        if (data is Map && data['modules'] is List) {
          return List<Map<String, dynamic>>.from(
            (data['modules'] as List<dynamic>).whereType<Map<String, dynamic>>(),
          );
        }
      }
    } catch (e) {
      debugPrint('[CustomApiProvider] getHomeModules error: $e');
    }
    return <Map<String, dynamic>>[];
  }

  @override
  Future<Lyrics> getLyrics(Track track) async => Lyrics.unavailable;

  @override
  Future<PagedResult<Genre>> getGenres() async =>
      const PagedResult<Genre>(items: <Genre>[], total: 0);

  @override
  Future<PagedResult<Track>> getTracksByGenre(
    String genreId, {
    int offset = 0,
    int limit = 20,
  }) =>
      search(genreId, offset: offset, limit: limit).then(
        (SearchResult s) => PagedResult<Track>(items: s.tracks, total: s.tracks.length),
      );

  @override
  Future<List<Album>> getArtistAlbums(String artistId, {String? language}) async {
    final String cleanName = (artistId.contains(':') ? artistId.split(':').last : artistId).trim();
    if (_baseUrl.isNotEmpty) {
      try {
        final Uri uri = Uri.parse('$_baseUrl/api/artist/${Uri.encodeComponent(cleanName)}').replace(
          queryParameters: <String, String>{
            'albums': '20',
            if (language != null && language.trim().isNotEmpty) 'lang': language.trim(),
          },
        );
        final http.Response res = await http.get(uri).timeout(const Duration(seconds: 12));
        if (res.statusCode == 200) {
          final Map<String, dynamic> body = jsonDecode(res.body) as Map<String, dynamic>;
          final List<dynamic> raw = (body['top_albums'] as List<dynamic>?) ?? <dynamic>[];
          if (raw.isNotEmpty) {
            final String artistLabel = (body['name'] as String?)?.trim().isNotEmpty == true
                ? body['name'].toString().trim()
                : cleanName;
            return raw.map((dynamic item) {
              final Map<String, dynamic> m = item as Map<String, dynamic>;
              final String art = _hiResArt(
                m['image']?.toString() ?? m['artwork_url']?.toString(),
              );
              // Prefer page artist name so cards never show "Unknown artist".
              final String subtitleArtist = (m['subtitle'] ?? m['artist'] ?? '')
                  .toString()
                  .trim();
              final String albumArtist = (subtitleArtist.isNotEmpty &&
                      subtitleArtist.toLowerCase() != 'unknown artist')
                  ? subtitleArtist
                  : artistLabel;
              return Album(
                id: 'custom_api:album:${m['id'] ?? ''}',
                providerId: id,
                providerAlbumId: m['id']?.toString() ?? '',
                title: m['title']?.toString() ?? m['name']?.toString() ?? 'Album',
                artists: <Artist>[
                  Artist(
                    id: 'custom_api:artist:$albumArtist',
                    providerId: id,
                    providerArtistId: albumArtist,
                    name: albumArtist.isNotEmpty ? albumArtist : 'Artist',
                  ),
                ],
                artworkUrl: art.isEmpty ? null : art,
              );
            }).toList();
          }
        }
      } catch (_) {}
    }
    return <Album>[];
  }

  @override
  Future<List<Track>> getArtistTopTracks(String artistId, {String? language}) async {
    final String cleanName = (artistId.contains(':') ? artistId.split(':').last : artistId).trim();
    if (_baseUrl.isNotEmpty) {
      try {
        final Uri uri = Uri.parse('$_baseUrl/api/artist/${Uri.encodeComponent(cleanName)}').replace(
          queryParameters: <String, String>{
            'songs': '30',
            if (language != null && language.trim().isNotEmpty) 'lang': language.trim(),
          },
        );
        final http.Response res = await http.get(uri).timeout(const Duration(seconds: 12));
        if (res.statusCode == 200) {
          final Map<String, dynamic> body = jsonDecode(res.body) as Map<String, dynamic>;
          final List<dynamic> raw = (body['top_songs'] as List<dynamic>?) ??
              (body['tracks'] as List<dynamic>?) ??
              <dynamic>[];
          if (raw.isNotEmpty) {
            final List<Track> tracks = raw.map((dynamic item) => _mapTrack(item as Map<String, dynamic>)).toList();
            if (tracks.isNotEmpty) return tracks;
          }
        }
      } catch (e) {
        debugPrint('[CustomApiProvider] getArtistTopTracks api error: $e');
      }
    }

    // High accuracy fallback: search and strictly filter to tracks by this artist
    final SearchResult s = await search(cleanName, limit: 40);
    final String lowerName = cleanName.toLowerCase();
    final List<Track> strict = s.tracks.where((Track t) {
      final String tArtists = t.artistNames.toLowerCase();
      if (tArtists.contains(lowerName)) return true;
      for (final Artist a in t.artists) {
        if (a.name.toLowerCase().contains(lowerName)) return true;
      }
      return false;
    }).toList();

    return strict.isNotEmpty ? strict : s.tracks;
  }

  @override
  Future<List<Artist>> getSimilarArtists(String artistId) async => <Artist>[];

  @override
  Future<List<Track>> getRadio(Track track, {int limit = 20}) async {
    final String cleanId = track.providerTrackId.isNotEmpty
        ? track.providerTrackId
        : (track.id.contains(':') ? track.id.split(':').last : track.id);
    final String artistName = track.artists.isNotEmpty ? track.artists.first.name : '';

    if (_baseUrl.isNotEmpty) {
      try {
        final String trackLang = (track.extra['language'] as String?) ?? '';
        final Uri uri = Uri.parse('$_baseUrl/api/related').replace(
          queryParameters: <String, String>{
            if (cleanId.isNotEmpty) 'id': cleanId,
            if (track.title.isNotEmpty) 'title': track.title,
            if (artistName.isNotEmpty) 'artist': artistName,
            if (trackLang.isNotEmpty) 'lang': trackLang,
            'limit': limit.toString(),
          },
        );
        final http.Response res = await http.get(uri).timeout(const Duration(seconds: 12));
        if (res.statusCode == 200) {
          final Map<String, dynamic> body = jsonDecode(res.body) as Map<String, dynamic>;
          final List<dynamic> rawTracks = (body['tracks'] as List<dynamic>?) ?? <dynamic>[];
          final List<Track> tracks = rawTracks.map((dynamic item) {
            return _mapTrack(item as Map<String, dynamic>);
          }).toList();
          if (tracks.isNotEmpty) {
            return tracks.where((Track t) => t.id != track.id).toList();
          }
        }
      } catch (e) {
        debugPrint('[CustomApiProvider] getRadio error: $e');
      }
    }

    final String query = artistName.isNotEmpty ? artistName : track.title;
    final SearchResult s = await search(query, limit: limit);
    return s.tracks.where((Track t) => t.id != track.id).toList();
  }

  // ---------------------------------------------------------------------------
  // Radio Stations Admin Management
  // ---------------------------------------------------------------------------
  Future<List<Map<String, dynamic>>> fetchRadioStations({
    String? lang,
    String? tier,
    String? state,
    String? district,
  }) async {
    final Map<String, String> query = <String, String>{};
    if (lang != null && lang.isNotEmpty && lang.toLowerCase() != 'all') {
      query['lang'] = lang.toLowerCase();
    }
    if (tier != null && tier.isNotEmpty && tier.toLowerCase() != 'all') {
      query['tier'] = tier.toLowerCase();
    }
    if (state != null && state.isNotEmpty && state.toLowerCase() != 'all') {
      query['state'] = state;
    }
    if (district != null && district.isNotEmpty && district.toLowerCase() != 'all') {
      query['district'] = district;
    }
    final Uri uri = Uri.parse('$_baseUrl/api/radio/stations').replace(
      queryParameters: query.isEmpty ? null : query,
    );
    final http.Response res = await http.get(uri).timeout(const Duration(seconds: 10));
    if (res.statusCode == 200) {
      final Map<String, dynamic> body = jsonDecode(res.body) as Map<String, dynamic>;
      final List<dynamic> list = (body['stations'] as List<dynamic>?) ?? <dynamic>[];
      return list.whereType<Map<String, dynamic>>().toList();
    }
    return <Map<String, dynamic>>[];
  }

  Future<Map<String, dynamic>> createRadioStation(Map<String, dynamic> data) async {
    final Uri uri = Uri.parse('$_baseUrl/api/radio/stations');
    final http.Response res = await http.post(
      uri,
      headers: _buildHeaders(),
      body: jsonEncode(data),
    ).timeout(const Duration(seconds: 10));
    if (res.statusCode >= 200 && res.statusCode < 300) {
      return jsonDecode(res.body) as Map<String, dynamic>;
    }
    throw ProviderException(id, message: 'Failed to create radio station (${res.statusCode})');
  }

  Future<Map<String, dynamic>> updateRadioStation(String stationId, Map<String, dynamic> data) async {
    final Uri uri = Uri.parse('$_baseUrl/api/radio/stations/$stationId');
    final http.Response res = await http.put(
      uri,
      headers: _buildHeaders(),
      body: jsonEncode(data),
    ).timeout(const Duration(seconds: 10));
    if (res.statusCode >= 200 && res.statusCode < 300) {
      return jsonDecode(res.body) as Map<String, dynamic>;
    }
    throw ProviderException(id, message: 'Failed to update radio station (${res.statusCode})');
  }

  Future<bool> deleteRadioStation(String stationId) async {
    final Uri uri = Uri.parse('$_baseUrl/api/radio/stations/$stationId');
    final http.Response res = await http.delete(
      uri,
      headers: _buildHeaders(),
    ).timeout(const Duration(seconds: 10));
    return res.statusCode >= 200 && res.statusCode < 300;
  }

  // ---------------------------------------------------------------------------
  // In-app notifications (admin broadcast → user inbox)
  // ---------------------------------------------------------------------------
  Future<List<Map<String, dynamic>>> fetchNotifications({
    int limit = 50,
    String? userId,
  }) async {
    if (_baseUrl.isEmpty) return <Map<String, dynamic>>[];
    final Map<String, String> qp = <String, String>{'limit': '$limit'};
    if (userId != null && userId.isNotEmpty) qp['user_id'] = userId;
    final Uri uri = Uri.parse('$_baseUrl/api/notifications').replace(
      queryParameters: qp,
    );
    final http.Response res = await http.get(uri).timeout(const Duration(seconds: 10));
    if (res.statusCode == 200) {
      final Map<String, dynamic> body = jsonDecode(res.body) as Map<String, dynamic>;
      final List<dynamic> list = (body['notifications'] as List<dynamic>?) ?? <dynamic>[];
      return list.whereType<Map<String, dynamic>>().toList();
    }
    return <Map<String, dynamic>>[];
  }

  Future<Map<String, dynamic>> createNotification(Map<String, dynamic> data) async {
    final Uri uri = Uri.parse('$_baseUrl/api/notifications');
    final http.Response res = await http.post(
      uri,
      headers: _buildHeaders(),
      body: jsonEncode(data),
    ).timeout(const Duration(seconds: 15));
    if (res.statusCode >= 200 && res.statusCode < 300) {
      return jsonDecode(res.body) as Map<String, dynamic>;
    }
    String msg = 'Failed to create notification (${res.statusCode})';
    try {
      final dynamic b = jsonDecode(res.body);
      if (b is Map && b['error'] != null) msg = b['error'].toString();
    } catch (_) {}
    throw ProviderException(id, message: msg);
  }

  Future<Map<String, dynamic>> sendFcmPush(Map<String, dynamic> data) async {
    final Uri uri = Uri.parse('$_baseUrl/api/fcm/send');
    final http.Response res = await http.post(
      uri,
      headers: _buildHeaders(),
      body: jsonEncode(data),
    ).timeout(const Duration(seconds: 20));
    if (res.statusCode >= 200 && res.statusCode < 300) {
      final dynamic body = jsonDecode(res.body);
      if (body is Map<String, dynamic>) return body;
      return <String, dynamic>{'success': true};
    }
    throw ProviderException(id, message: 'FCM send failed (${res.statusCode})');
  }

  Future<List<Map<String, dynamic>>> fetchFcmTokens() async {
    final Uri uri = Uri.parse('$_baseUrl/api/fcm/tokens');
    final http.Response res = await http
        .get(uri, headers: _buildHeaders())
        .timeout(const Duration(seconds: 10));
    if (res.statusCode == 200) {
      final Map<String, dynamic> body = jsonDecode(res.body) as Map<String, dynamic>;
      final List<dynamic> list = (body['tokens'] as List<dynamic>?) ?? <dynamic>[];
      return list.whereType<Map<String, dynamic>>().toList();
    }
    return <Map<String, dynamic>>[];
  }

  Future<Map<String, dynamic>> fetchAnalyticsSummary() async {
    final Uri uri = Uri.parse('$_baseUrl/api/analytics/summary');
    final http.Response res = await http
        .get(uri, headers: _buildHeaders())
        .timeout(const Duration(seconds: 10));
    if (res.statusCode == 200) {
      final dynamic body = jsonDecode(res.body);
      if (body is Map<String, dynamic>) {
        final dynamic nested = body['data'];
        if (nested is Map<String, dynamic>) return nested;
        return body;
      }
    }
    return <String, dynamic>{};
  }

  Future<bool> deleteNotification(String notifId) async {
    final Uri uri = Uri.parse('$_baseUrl/api/notifications/$notifId');
    final http.Response res = await http.delete(
      uri,
      headers: _buildHeaders(),
    ).timeout(const Duration(seconds: 10));
    return res.statusCode >= 200 && res.statusCode < 300;
  }

  Future<Map<String, dynamic>> updateNotification(
    String notifId,
    Map<String, dynamic> data,
  ) async {
    final Uri uri = Uri.parse('$_baseUrl/api/notifications/$notifId');
    final http.Response res = await http.put(
      uri,
      headers: _buildHeaders(),
      body: jsonEncode(data),
    ).timeout(const Duration(seconds: 15));
    if (res.statusCode >= 200 && res.statusCode < 300) {
      return jsonDecode(res.body) as Map<String, dynamic>;
    }
    throw ProviderException(id, message: 'Failed to update notification (${res.statusCode})');
  }

  // ---------------------------------------------------------------------------
  // Library Discovery Categories Admin Management
  // ---------------------------------------------------------------------------
  Future<List<Map<String, dynamic>>> fetchLibraryCategories() async {
    final Uri uri = Uri.parse('$_baseUrl/api/library/categories');
    final http.Response res = await http.get(uri).timeout(const Duration(seconds: 10));
    if (res.statusCode == 200) {
      final Map<String, dynamic> body = jsonDecode(res.body) as Map<String, dynamic>;
      final List<dynamic> list = (body['categories'] as List<dynamic>?) ?? <dynamic>[];
      return list.whereType<Map<String, dynamic>>().toList();
    }
    return <Map<String, dynamic>>[];
  }

  Future<Map<String, dynamic>> createLibraryCategory(Map<String, dynamic> data) async {
    final Uri uri = Uri.parse('$_baseUrl/api/library/categories');
    final http.Response res = await http.post(
      uri,
      headers: _buildHeaders(),
      body: jsonEncode(data),
    ).timeout(const Duration(seconds: 10));
    if (res.statusCode >= 200 && res.statusCode < 300) {
      return jsonDecode(res.body) as Map<String, dynamic>;
    }
    throw ProviderException(id, message: 'Failed to create library category (${res.statusCode})');
  }

  Future<Map<String, dynamic>> updateLibraryCategory(String catId, Map<String, dynamic> data) async {
    final Uri uri = Uri.parse('$_baseUrl/api/library/categories/$catId');
    final http.Response res = await http.put(
      uri,
      headers: _buildHeaders(),
      body: jsonEncode(data),
    ).timeout(const Duration(seconds: 10));
    if (res.statusCode >= 200 && res.statusCode < 300) {
      return jsonDecode(res.body) as Map<String, dynamic>;
    }
    throw ProviderException(id, message: 'Failed to update library category (${res.statusCode})');
  }

  Future<bool> deleteLibraryCategory(String catId) async {
    final Uri uri = Uri.parse('$_baseUrl/api/library/categories/$catId');
    final http.Response res = await http.delete(
      uri,
      headers: _buildHeaders(),
    ).timeout(const Duration(seconds: 10));
    return res.statusCode >= 200 && res.statusCode < 300;
  }
}
