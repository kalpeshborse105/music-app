import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/storage/settings_store.dart';
import '../../data/music_repository.dart';
import '../../domain/models/album.dart';
import '../../domain/models/artist.dart';
import '../../domain/models/catalog_section.dart';
import '../../domain/models/track.dart';
import '../services/track_actions.dart';
import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';
import '../widgets/cards.dart';
import '../widgets/mini_player.dart';
import '../widgets/state_views.dart';
import '../widgets/track_tile.dart';
import 'album_screen.dart';
import 'artist_screen.dart';
import 'list_screen.dart';

/// "See all" for a Home display_group: all playlists/albums/artists + songs.
class CatalogGroupScreen extends StatefulWidget {
  final String groupTitle;
  final List<CatalogSection> sections;

  const CatalogGroupScreen({
    super.key,
    required this.groupTitle,
    required this.sections,
  });

  @override
  State<CatalogGroupScreen> createState() => _CatalogGroupScreenState();
}

class _CatalogGroupScreenState extends State<CatalogGroupScreen> {
  late List<CatalogSection> _sections;
  bool _hydrating = false;

  @override
  void initState() {
    super.initState();
    _sections = List<CatalogSection>.from(widget.sections);
    WidgetsBinding.instance.addPostFrameCallback((_) => _hydrateThin());
  }

  Future<void> _hydrateThin() async {
    final MusicRepository repo = context.read<MusicRepository>();
    final String langCsv = context.read<SettingsStore>().preferredLanguagesCsv;
    final List<CatalogSection> thin = _sections
        .where(
          (CatalogSection s) =>
              s.sourceType != 'artist' && s.items.isEmpty && s.sectionKey.isNotEmpty,
        )
        .take(12)
        .toList();
    if (thin.isEmpty) return;
    setState(() => _hydrating = true);
    final Map<String, CatalogSection> byKey = <String, CatalogSection>{
      for (final CatalogSection s in _sections) s.sectionKey: s,
    };
    for (final CatalogSection s in thin) {
      try {
        final CatalogSection? full = await repo.getCatalogSectionDetail(
          s.sectionKey,
          lang: langCsv,
        );
        if (full != null) {
          byKey[s.sectionKey] = full;
        }
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _sections = byKey.values.toList()
        ..sort((CatalogSection a, CatalogSection b) =>
            a.position.compareTo(b.position));
      _hydrating = false;
    });
  }

  List<Track> get _allSongs {
    final List<Track> out = <Track>[];
    final Set<String> seen = <String>{};
    for (final CatalogSection s in _sections) {
      for (final Track t in s.items) {
        if (seen.add(t.id)) out.add(t);
      }
    }
    return out;
  }

  Future<void> _openSection(CatalogSection section) async {
    CatalogSection resolved = section;
    if (section.sourceType != 'artist' && section.items.isEmpty) {
      try {
        final String langCsv =
            context.read<SettingsStore>().preferredLanguagesCsv;
        final CatalogSection? full = await context
            .read<MusicRepository>()
            .getCatalogSectionDetail(section.sectionKey, lang: langCsv);
        if (full != null && full.items.isNotEmpty) resolved = full;
      } catch (_) {}
    }
    if (!mounted) return;
    if (resolved.sourceType == 'artist') {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ArtistScreen(
            artist: Artist(
              id: 'custom_api:artist:${resolved.sourceId}',
              providerId: 'custom_api',
              providerArtistId: resolved.sourceId,
              name: resolved.displayTitle,
              imageUrl: resolved.effectiveArtworkUrl,
            ),
          ),
        ),
      );
      return;
    }
    if (resolved.sourceType == 'album') {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => AlbumScreen(
            album: Album(
              id: 'custom_api:album:${resolved.sourceId}',
              providerId: 'custom_api',
              providerAlbumId: resolved.sourceId,
              title: resolved.displayTitle,
              artists: resolved.items.isNotEmpty
                  ? resolved.items.first.artists
                  : const <Artist>[],
              artworkUrl: resolved.effectiveArtworkUrl,
            ),
            initialTracks: resolved.items,
          ),
        ),
      );
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TrackListScreen(
          title: resolved.displayTitle,
          tracks: resolved.items,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final List<Track> songs = _allSongs;
    return Scaffold(
      appBar: AppBar(title: Text(widget.groupTitle)),
      bottomNavigationBar: const SafeArea(
        top: false,
        child: MiniPlayer(),
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: <Widget>[
          if (_hydrating)
            const LinearProgressIndicator(minHeight: 2),
          const SectionHeader(title: 'Playlists & albums'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: _sections.length,
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
                childAspectRatio: 0.72,
              ),
              itemBuilder: (BuildContext ctx, int i) {
                final CatalogSection sec = _sections[i];
                final int count =
                    sec.items.isNotEmpty ? sec.items.length : 0;
                final String badge = sec.sourceType == 'artist'
                    ? 'ARTIST'
                    : (sec.sourceType == 'album'
                        ? 'ALBUM'
                        : (sec.sourceType == 'song' || sec.sourceType == 'track'
                            ? 'TRACK'
                            : 'PLAYLIST'));
                return MediaCard(
                  title: sec.displayTitle,
                  subtitle: count > 0 ? '$count songs' : (sec.subtitle ?? ''),
                  imageUrl: sec.effectiveArtworkUrl ??
                      (sec.items.isNotEmpty
                          ? sec.items.first.artworkUrl
                          : null),
                  badgeText: badge,
                  badgeColor: AppColors.secondary,
                  circle: sec.sourceType == 'artist',
                  onTap: () => _openSection(sec),
                  onPlay: () async {
                    CatalogSection resolved = sec;
                    if (resolved.items.isEmpty) {
                      try {
                        final String langCsv = context
                            .read<SettingsStore>()
                            .preferredLanguagesCsv;
                        final CatalogSection? full = await context
                            .read<MusicRepository>()
                            .getCatalogSectionDetail(
                              sec.sectionKey,
                              lang: langCsv,
                            );
                        if (full != null) resolved = full;
                      } catch (_) {}
                    }
                    if (!context.mounted) return;
                    if (resolved.items.isNotEmpty) {
                      TrackActions.play(
                        context,
                        resolved.items.first,
                        queue: resolved.items,
                      );
                    } else {
                      _openSection(sec);
                    }
                  },
                );
              },
            ),
          ),
          if (songs.isNotEmpty) ...<Widget>[
            SectionHeader(
              title: 'Songs in this group',
              actionLabel: songs.length > 20 ? 'See all' : null,
              onAction: songs.length > 20
                  ? () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => TrackListScreen(
                            title: widget.groupTitle,
                            tracks: songs,
                          ),
                        ),
                      )
                  : null,
            ),
            for (final Track t in songs.take(40))
              TrackTile(
                track: t,
                onTap: () => TrackActions.play(context, t, queue: songs),
              ),
          ],
        ],
      ),
    );
  }
}
