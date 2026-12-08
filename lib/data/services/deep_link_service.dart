import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/material.dart';

import '../../app/app.dart';
import '../../core/utils/app_messenger.dart';
import '../../core/utils/logger.dart';
import '../../domain/models/album.dart';
import '../../domain/models/artist.dart';
import '../../domain/models/catalog_section.dart';
import '../../domain/models/playlist.dart';
import '../../domain/models/track.dart';
import '../../ui/screens/album_screen.dart';
import '../../ui/screens/app_shell.dart';
import '../../ui/screens/artist_screen.dart';
import '../../ui/screens/list_screen.dart';
import '../../ui/screens/player_screen.dart';
import '../../ui/services/track_actions.dart';
import '../music_repository.dart';
import 'fcm_service.dart';

/// Handles https://beats…/song|album|artist|playlist and
/// com.kalpkrut.beats://song/… plus FCM notification taps.
class DeepLinkService {
  DeepLinkService._();
  static final DeepLinkService instance = DeepLinkService._();

  StreamSubscription<Uri>? _sub;
  MusicRepository? _repo;
  bool _booted = false;
  String? _lastHandled;

  Future<void> start(MusicRepository repo) async {
    _repo = repo;
    if (_booted) return;
    _booted = true;

    FcmService.instance.onNotificationOpen = (Map<String, dynamic> data) {
      openFromPayload(data);
    };

    try {
      final AppLinks links = AppLinks();
      final Uri? initial = await links.getInitialLink();
      if (initial != null) {
        Future<void>.delayed(const Duration(milliseconds: 1200), () {
          openUri(initial);
        });
      }
      _sub = links.uriLinkStream.listen(
        openUri,
        onError: (Object e) {
          Logger.warn('deep link stream error', error: e);
        },
      );
    } catch (e) {
      Logger.warn('deep link init failed', error: e);
    }
  }

  void dispose() {
    _sub?.cancel();
    _sub = null;
  }

  void openFromPayload(Map<String, dynamic> data) {
    final String title =
        '${data['preview_title'] ?? data['title'] ?? ''}'.trim();

    // Prefer explicit share / deep-link URL when admin/FCM includes one.
    for (final String key in <String>[
      'url',
      'link',
      'deep_link',
      'share_url',
      'click_action',
    ]) {
      final String raw = '${data[key] ?? ''}'.trim();
      if (raw.startsWith('http://') ||
          raw.startsWith('https://') ||
          raw.startsWith('com.kalpkrut.beats://')) {
        try {
          openUri(Uri.parse(raw));
          return;
        } catch (_) {}
      }
    }

    final String type = '${data['target_type'] ?? data['type'] ?? ''}'
        .toLowerCase()
        .trim();
    final String id = '${data['target_id'] ?? data['id'] ?? ''}'.trim();
    if (id.isEmpty) return;

    if (id.startsWith('http://') ||
        id.startsWith('https://') ||
        id.startsWith('com.kalpkrut.beats://')) {
      try {
        openUri(Uri.parse(id));
        return;
      } catch (_) {}
    }

    openTyped(
      type.isEmpty ? 'song' : type,
      id,
      title: title,
    );
  }

  void openUri(Uri uri) {
    // Custom scheme: com.kalpkrut.beats://song/ID
    // HTTPS: https://beats.kalpkrutinfotech.com/song/ID
    final bool isAppScheme = uri.scheme == 'com.kalpkrut.beats';
    final bool isHttpsHost = uri.host == 'beats.kalpkrutinfotech.com';
    if (!isAppScheme && !isHttpsHost && uri.host.isNotEmpty) {
      return;
    }
    if (uri.host == 'login-callback' || uri.path.contains('login-callback')) {
      return;
    }

    final List<String> parts = uri.pathSegments
        .where((String s) => s.isNotEmpty)
        .toList();

    String type = '';
    String id = '';

    if (isAppScheme) {
      // host is type (song/album/…), path is id
      type = uri.host.toLowerCase();
      if (parts.isNotEmpty) {
        id = Uri.decodeComponent(parts.join('/'));
      } else if (uri.path.isNotEmpty) {
        id = Uri.decodeComponent(uri.path.replaceFirst('/', ''));
      }
    } else {
      if (parts.isEmpty) return;
      type = parts.first.toLowerCase();
      if (type == 'share' && parts.length >= 3) {
        type = parts[1].toLowerCase();
        id = Uri.decodeComponent(parts.sublist(2).join('/'));
      } else if (type == 'track') {
        type = 'song';
        // /track/custom_api/ID or /track/ID
        if (parts.length >= 3 && parts[1] == 'custom_api') {
          id = Uri.decodeComponent(parts.sublist(2).join('/'));
        } else if (parts.length >= 2) {
          id = Uri.decodeComponent(parts.sublist(1).join('/'));
          if (id == 'custom_api' && parts.length >= 3) {
            id = Uri.decodeComponent(parts.sublist(2).join('/'));
          }
        }
      } else if (parts.length >= 2) {
        id = Uri.decodeComponent(parts.sublist(1).join('/'));
      }
    }

    if (id.isEmpty || type.isEmpty) return;
    if (id == 'custom_api') return;
    openTyped(type, id);
  }

  Future<void> openTyped(String type, String id, {String title = ''}) async {
    String clean = id.trim();
    try {
      clean = Uri.decodeComponent(clean);
    } catch (_) {}
    if (clean.startsWith('http://') || clean.startsWith('https://')) {
      // Full URL as id — open via URI parser when path looks like our share links.
      try {
        final Uri asUri = Uri.parse(clean);
        if (asUri.host.contains('kalpkrut') ||
            asUri.scheme == 'com.kalpkrut.beats') {
          openUri(asUri);
          return;
        }
      } catch (_) {}
    } else if (clean.contains(':') &&
        !clean.startsWith('content://') &&
        !clean.startsWith('file://')) {
      // custom_api:album:TOKEN → TOKEN (keep last segment)
      clean = clean.split(':').last;
    }
    final String kind = type.toLowerCase().trim();
    final String dedupeKey = '$kind:$clean';
    if (_lastHandled == dedupeKey) return;
    _lastHandled = dedupeKey;
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (_lastHandled == dedupeKey) _lastHandled = null;
    });

    NavigatorState? nav = KalpkrutBeatsApp.navigatorKey.currentState;
    if (nav == null) {
      Future<void>.delayed(const Duration(milliseconds: 700), () {
        _lastHandled = null;
        openTyped(type, id, title: title);
      });
      return;
    }
    final BuildContext ctx = nav.context;
    if (!ctx.mounted) return;

    try {
      if (kind == 'song' || kind == 'track') {
        await _openSong(ctx, clean, title: title);
        return;
      }
      if (kind == 'radio') {
        AppShell.selectTab(ctx, 2);
        return;
      }
      if (kind == 'album') {
        await _openAlbum(ctx, clean, title: title);
        return;
      }
      if (kind == 'artist') {
        final String artistId = clean.replaceFirst('custom_api:artist:', '');
        nav.push(
          MaterialPageRoute<void>(
            builder: (_) => ArtistScreen(
              artist: Artist(
                id: 'custom_api:artist:$artistId',
                providerId: 'custom_api',
                providerArtistId: artistId,
                name: title.isNotEmpty ? title : 'Artist',
              ),
            ),
          ),
        );
        return;
      }
      if (kind == 'playlist' || kind == 'catalog') {
        await _openPlaylist(ctx, clean, title: title);
        return;
      }
    } catch (e) {
      Logger.warn('deep link open failed', error: e);
    }
  }

  Future<void> _openAlbum(
    BuildContext context,
    String id, {
    String title = '',
  }) async {
    final String albumId = id
        .replaceFirst('custom_api:album:', '')
        .replaceFirst('album:', '')
        .trim();
    if (albumId.isEmpty) return;

    Album album = Album(
      id: 'custom_api:album:$albumId',
      providerId: 'custom_api',
      providerAlbumId: albumId,
      title: title.isNotEmpty ? title : 'Album',
    );

    final MusicRepository? repo = _repo;
    List<Track>? tracks;
    if (repo != null) {
      try {
        final Album resolved = await repo.getAlbum(album);
        album = resolved;
      } catch (_) {}
      try {
        tracks = await repo.albumTrackList(album);
      } catch (_) {}
      // Fallback: treat id as a song token / URL if album resolve fails.
      if (tracks == null || tracks.isEmpty) {
        try {
          final Track? single = await repo.resolveTrack(albumId);
          if (single != null) {
            if (!context.mounted) return;
            await TrackActions.play(context, single);
            KalpkrutBeatsApp.navigatorKey.currentState?.push(
              MaterialPageRoute<void>(builder: (_) => const PlayerScreen()),
            );
            return;
          }
        } catch (_) {}
      }
    }

    if (!context.mounted) return;
    KalpkrutBeatsApp.navigatorKey.currentState?.push(
      MaterialPageRoute<void>(
        builder: (_) => AlbumScreen(
          album: album,
          initialTracks: tracks,
        ),
      ),
    );
  }

  Future<void> _openSong(
    BuildContext context,
    String id, {
    String title = '',
  }) async {
    final MusicRepository? repo = _repo;
    Track? track;
    if (repo != null) {
      // 1. Try resolveTrack first (supports full JioSaavn URL, token, or song ID).
      try {
        track = await repo.resolveTrack(id);
      } catch (_) {}
      // 2. Direct provider lookup fallback.
      if (track == null) {
        try {
          track = await repo.getTrackByProviderId(id);
        } catch (_) {}
      }
    }
    if (!context.mounted) return;
    if (track != null) {
      await TrackActions.play(context, track);
      KalpkrutBeatsApp.navigatorKey.currentState?.push(
        PageRouteBuilder<void>(
          pageBuilder: (_, Animation<double> a, Animation<double> sa) => const PlayerScreen(),
          transitionsBuilder: (_, Animation<double> a, Animation<double> sa, Widget child) {
            return FadeTransition(
              opacity: a,
              child: SlideTransition(
                position: Tween<Offset>(
                  begin: const Offset(0, 0.08),
                  end: Offset.zero,
                ).animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)),
                child: child,
              ),
            );
          },
        ),
      );
      return;
    }
    if (title.isNotEmpty) {
      AppMessenger.show('Playing $title...');
    }
  }

  Future<void> _openPlaylist(
    BuildContext context,
    String id, {
    String title = '',
  }) async {
    final MusicRepository? repo = _repo;
    List<Track> tracks = <Track>[];
    String resolvedTitle = title.isNotEmpty ? title : 'Playlist';

    if (repo != null) {
      // 1. Check if it matches a catalog section in Supabase
      try {
        final CatalogSection? sec = await repo.getCatalogSectionDetail(id);
        if (sec != null) {
          if (sec.displayTitle.isNotEmpty) resolvedTitle = sec.displayTitle;
          tracks = sec.items;
        }
      } catch (_) {}

      // 2. Try fetching as playlist
      if (tracks.isEmpty) {
        try {
          final Playlist? pl = await repo.getPlaylist(id);
          if (pl != null) {
            if (pl.title.isNotEmpty) resolvedTitle = pl.title;
            tracks = pl.tracks;
          }
        } catch (_) {}
      }

      // 3. Fallback: single track in case target_type was misclassified as playlist
      if (tracks.isEmpty) {
        try {
          final Track? single = await repo.resolveTrack(id);
          if (single != null) {
            if (!context.mounted) return;
            await TrackActions.play(context, single);
            KalpkrutBeatsApp.navigatorKey.currentState?.push(
              MaterialPageRoute<void>(builder: (_) => const PlayerScreen()),
            );
            return;
          }
        } catch (_) {}
      }
    }

    if (!context.mounted) return;
    KalpkrutBeatsApp.navigatorKey.currentState?.push(
      MaterialPageRoute<void>(
        builder: (_) => TrackListScreen(
          title: resolvedTitle,
          tracks: tracks,
        ),
      ),
    );
  }
}
