import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/storage/settings_store.dart';
import '../../data/music_repository.dart';
import '../../domain/models/album.dart';
import '../../domain/models/artist.dart';
import '../../domain/models/track.dart';
import '../../state/library_controller.dart';
import '../services/track_actions.dart';
import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';
import '../widgets/admob_banner_card.dart';
import '../widgets/app_sheets.dart';
import '../widgets/artwork.dart';
import '../widgets/cards.dart';
import '../widgets/mini_player.dart';
import '../widgets/state_views.dart';
import '../widgets/track_tile.dart';

/// Artist detail — verified tick matches Library search (Icons.verified_rounded).
class ArtistScreen extends StatefulWidget {
  final Artist artist;
  const ArtistScreen({super.key, required this.artist});

  @override
  State<ArtistScreen> createState() => _ArtistScreenState();
}

class _ArtistScreenState extends State<ArtistScreen> {
  late Future<List<Track>> _topTracks;
  late Future<List<Album>> _albums;
  bool _loaded = false;
  String? _resolvedImageUrl;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loaded) return;
    _loaded = true;
    final String lang = context.read<SettingsStore>().preferredLanguagesCsv;
    final MusicRepository repo = context.read<MusicRepository>();
    _topTracks = repo.artistTopTracks(widget.artist, language: lang);
    _albums = repo.artistAlbums(widget.artist, language: lang);
    _resolvedImageUrl = widget.artist.imageUrl;
    // Fill missing artist cover from API / top-track art.
    if (_resolvedImageUrl == null || _resolvedImageUrl!.trim().isEmpty) {
      unawaited(_enrichArtistImage(repo));
    }
  }

  Future<void> _enrichArtistImage(MusicRepository repo) async {
    try {
      final Artist full = await repo.getArtist(widget.artist);
      final String? fromApi = full.imageUrl;
      if (fromApi != null && fromApi.trim().isNotEmpty && mounted) {
        setState(() => _resolvedImageUrl = fromApi);
        return;
      }
    } catch (_) {}
    try {
      final List<Track> tracks = await _topTracks;
      for (final Track t in tracks) {
        final String? art = t.artworkUrl;
        if (art != null && art.trim().isNotEmpty) {
          if (mounted) setState(() => _resolvedImageUrl = art);
          return;
        }
      }
    } catch (_) {}
  }

  /// Prefer albums attributed to this artist only (no random cross-artist rows).
  List<Album> _scopedAlbums(List<Album> albums) {
    final String needle = widget.artist.name.trim().toLowerCase();
    if (needle.isEmpty) return albums;
    final List<Album> match = albums.where((Album a) {
      if (a.artists.isEmpty) return true; // fill name below
      return a.artists.any(
        (Artist x) => x.name.toLowerCase().contains(needle) || needle.contains(x.name.toLowerCase()),
      );
    }).toList();
    return match.isNotEmpty ? match : albums;
  }

  Album _withArtistName(Album album) {
    if (album.artists.isNotEmpty &&
        album.artists.first.name.trim().isNotEmpty &&
        album.artists.first.name.toLowerCase() != 'unknown artist') {
      return album;
    }
    return Album(
      id: album.id,
      providerId: album.providerId,
      providerAlbumId: album.providerAlbumId,
      title: album.title,
      artists: <Artist>[widget.artist],
      artworkUrl: album.artworkUrl,
      year: album.year,
      trackCount: album.trackCount,
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool following =
        context.watch<LibraryController>().isFollowingArtist(widget.artist.id);

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.artist.name),
        actions: <Widget>[
          IconButton(
            icon: const Icon(Icons.share_rounded),
            tooltip: 'Share artist',
            onPressed: () => TrackActions.shareArtist(context, widget.artist),
          ),
        ],
      ),
      bottomNavigationBar: const SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            AdMobBannerCard(
              margin: EdgeInsets.fromLTRB(12, 0, 12, 4),
            ),
            MiniPlayer(),
          ],
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 140),
        children: <Widget>[
          Padding(
            padding: AppSpacing.screen,
            child: Column(
              children: <Widget>[
                Stack(
                  clipBehavior: Clip.none,
                  children: <Widget>[
                    ClipOval(
                      child: Artwork(
                        url: _resolvedImageUrl ?? widget.artist.imageUrl,
                        size: 140,
                        radius: 70,
                        fallbackIcon: Icons.person_rounded,
                      ),
                    ),
                    const Positioned(
                      right: 4,
                      bottom: 4,
                      child: Icon(
                        Icons.verified_rounded,
                        size: 26,
                        color: Color(0xFF4FC3F7),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                // Same verified pattern as Library → Artists search rows.
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        widget.artist.name,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontFamily: 'Plus Jakarta Sans',
                          fontSize: 24,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    const Icon(
                      Icons.verified_rounded,
                      size: 20,
                      color: AppColors.secondary,
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                const Text(
                  'Verified Artist',
                  style: TextStyle(
                    color: AppColors.textSecondaryDark,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: following
                        ? AppColors.surfaceContainerHigh
                        : AppColors.primary,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: () => context
                      .read<LibraryController>()
                      .toggleFollowArtist(widget.artist),
                  icon: Icon(
                    following
                        ? Icons.check_rounded
                        : Icons.person_add_alt_1_rounded,
                  ),
                  label: Text(following ? 'Following' : 'Follow'),
                ),
              ],
            ),
          ),
          FutureBuilder<List<Album>>(
            future: _albums,
            builder: (BuildContext context, AsyncSnapshot<List<Album>> snap) {
              final List<Album> albums = _scopedAlbums(snap.data ?? <Album>[])
                  .map(_withArtistName)
                  .toList();
              if (albums.isEmpty) return const SizedBox.shrink();
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const SectionHeader(title: 'Discography & Albums'),
                  SizedBox(
                    height: 196,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      padding: AppSpacing.screen,
                      itemCount: albums.length,
                      separatorBuilder: (_, __) =>
                          const SizedBox(width: AppSpacing.md),
                      itemBuilder: (BuildContext c, int i) => MediaCard.forAlbum(
                        album: albums[i],
                        onTap: () => TrackActions.openAlbum(context, albums[i]),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
          const SectionHeader(title: 'Popular Tracks'),
          FutureBuilder<List<Track>>(
            future: _topTracks,
            builder: (BuildContext context, AsyncSnapshot<List<Track>> snap) {
              if (snap.connectionState == ConnectionState.waiting) {
                return const Padding(
                  padding: EdgeInsets.all(AppSpacing.xl),
                  child: LoadingView(),
                );
              }
              if (snap.hasError) {
                return Padding(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  child: MessageView.fromError(snap.error!),
                );
              }
              final List<Track> tracks = snap.data ?? <Track>[];
              if (tracks.isEmpty) {
                return const Padding(
                  padding: EdgeInsets.all(AppSpacing.lg),
                  child: MessageView(
                    icon: Icons.music_off_rounded,
                    title: 'No tracks available',
                  ),
                );
              }
              return Column(
                children: <Widget>[
                  for (int i = 0; i < tracks.length; i++)
                    TrackTile(
                      track: tracks[i],
                      index: i,
                      onTap: () =>
                          TrackActions.playAll(context, tracks, startIndex: i),
                      onMenu: () => showTrackActionsSheet(context, tracks[i]),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}
