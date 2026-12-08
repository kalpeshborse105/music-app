import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/storage/settings_store.dart';
import '../../data/music_repository.dart';
import '../../domain/models/album.dart';
import '../../domain/models/artist.dart';
import '../../domain/models/track.dart';
import '../../domain/playback/playback_controller.dart';
import '../../state/library_controller.dart';
import '../services/track_actions.dart';
import '../theme/app_spacing.dart';
import '../widgets/admob_banner_card.dart';
import '../widgets/app_sheets.dart';
import '../widgets/artwork.dart';
import '../widgets/cards.dart';
import '../widgets/mini_player.dart';
import '../widgets/state_views.dart';
import '../widgets/track_tile.dart';
// SectionHeader lives in state_views.dart

/// Album detail: cover, metadata, track list, play/shuffle/favorite (spec §21).
class AlbumScreen extends StatefulWidget {
  final Album album;
  final List<Track>? initialTracks;

  const AlbumScreen({
    super.key,
    required this.album,
    this.initialTracks,
  });

  @override
  State<AlbumScreen> createState() => _AlbumScreenState();
}

class _AlbumScreenState extends State<AlbumScreen> {
  late Future<List<Track>> _future = (widget.initialTracks != null &&
          widget.initialTracks!.isNotEmpty)
      ? Future<List<Track>>.value(widget.initialTracks)
      : _load();
  Future<List<Album>>? _moreAlbums;

  Future<List<Track>> _load() =>
      context.read<MusicRepository>().albumTrackList(widget.album);

  void _ensureMoreAlbums(List<Track> tracks) {
    if (_moreAlbums != null) return;
    Artist? artist;
    if (tracks.isNotEmpty && tracks.first.artists.isNotEmpty) {
      artist = tracks.first.artists.first;
    } else if (widget.album.artists.isNotEmpty) {
      artist = widget.album.artists.first;
    }
    if (artist == null || artist.name.trim().isEmpty) {
      _moreAlbums = Future<List<Album>>.value(const <Album>[]);
      return;
    }
    final String lang = context.read<SettingsStore>().preferredLanguagesCsv;
    _moreAlbums = context.read<MusicRepository>().artistAlbums(
          artist,
          language: lang,
        );
  }

  String? _coverUrl(List<Track>? tracks) {
    final String? albumArt = widget.album.artworkUrl;
    if (albumArt != null && albumArt.trim().isNotEmpty) {
      return Artwork.upgradeUrl(albumArt);
    }
    if (tracks != null && tracks.isNotEmpty) {
      final String? t = tracks.first.artworkUrl;
      if (t != null && t.trim().isNotEmpty) return Artwork.upgradeUrl(t);
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final PlaybackController pc = context.watch<PlaybackController>();
    final bool saved =
        context.watch<LibraryController>().isAlbumSaved(widget.album.id);
    return Scaffold(
      appBar: AppBar(
        actions: <Widget>[
          IconButton(
            icon: const Icon(Icons.share_rounded),
            tooltip: 'Share album',
            onPressed: () => TrackActions.shareAlbum(context, widget.album),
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
      body: FutureBuilder<List<Track>>(
        future: _future,
        builder: (BuildContext context, AsyncSnapshot<List<Track>> snap) {
          if (snap.hasData && snap.data!.isNotEmpty) {
            _ensureMoreAlbums(snap.data!);
          }
          return CustomScrollView(
            slivers: <Widget>[
              SliverToBoxAdapter(
                child: Padding(
                  padding: AppSpacing.screen,
                  child: Column(
                    children: <Widget>[
                      Artwork(
                        url: _coverUrl(snap.data),
                        size: 180,
                        radius: AppSpacing.radiusLg,
                        fallbackIcon: Icons.album_rounded,
                      ),
                      const SizedBox(height: AppSpacing.lg),
                      Text(
                        widget.album.title,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                      const SizedBox(height: 4),
                      Text(widget.album.artistNames,
                          style: Theme.of(context).textTheme.bodySmall),
                      if (widget.album.year != null)
                        Text('${widget.album.year}',
                            style: Theme.of(context).textTheme.bodySmall),
                      const SizedBox(height: AppSpacing.lg),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: <Widget>[
                          FilledButton.icon(
                            onPressed: (snap.data?.isEmpty ?? true)
                                ? null
                                : () =>
                                    TrackActions.playAll(context, snap.data!),
                            icon: const Icon(Icons.play_arrow_rounded),
                            label: const Text('Play'),
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          IconButton(
                            tooltip:
                                saved ? 'Remove from library' : 'Save album',
                            onPressed: () => context
                                .read<LibraryController>()
                                .toggleSaveAlbum(widget.album),
                            icon: Icon(saved
                                ? Icons.favorite_rounded
                                : Icons.favorite_border_rounded),
                          ),
                        ],
                      ),
                      const Divider(height: AppSpacing.xl),
                    ],
                  ),
                ),
              ),
              if (snap.connectionState == ConnectionState.waiting)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: LoadingView(),
                )
              else if (snap.hasError)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: MessageView.fromError(snap.error!,
                      onRetry: () => setState(() => _future = _load())),
                )
              else if ((snap.data ?? <Track>[]).isEmpty)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: MessageView(
                    icon: Icons.music_off_rounded,
                    title: 'No tracks available',
                  ),
                )
              else
                ...<Widget>[
                  for (final Widget sliver in _trackSlivers(pc, snap.data!))
                    sliver,
                  if (_moreAlbums != null)
                    SliverToBoxAdapter(
                      child: FutureBuilder<List<Album>>(
                        future: _moreAlbums,
                        builder: (
                          BuildContext context,
                          AsyncSnapshot<List<Album>> moreSnap,
                        ) {
                          final Artist? focus = widget.album.artists.isNotEmpty
                              ? widget.album.artists.first
                              : ((snap.data?.isNotEmpty ?? false) &&
                                      snap.data!.first.artists.isNotEmpty
                                  ? snap.data!.first.artists.first
                                  : null);
                          final String needle =
                              (focus?.name ?? widget.album.artistNames)
                                  .trim()
                                  .toLowerCase();
                          List<Album> more = (moreSnap.data ?? <Album>[])
                              .where(
                                (Album a) =>
                                    a.id != widget.album.id &&
                                    a.providerAlbumId !=
                                        widget.album.providerAlbumId,
                              )
                              .map((Album a) {
                            if (a.artists.isNotEmpty &&
                                a.artists.first.name
                                    .toLowerCase()
                                    .contains('unknown') ==
                                    false) {
                              return a;
                            }
                            if (focus == null) return a;
                            return Album(
                              id: a.id,
                              providerId: a.providerId,
                              providerAlbumId: a.providerAlbumId,
                              title: a.title,
                              artists: <Artist>[focus],
                              artworkUrl: a.artworkUrl,
                              year: a.year,
                              trackCount: a.trackCount,
                            );
                          }).toList();
                          if (needle.isNotEmpty && needle != 'unknown artist') {
                            final List<Album> scoped = more
                                .where(
                                  (Album a) => a.artists.any(
                                    (Artist x) =>
                                        x.name.toLowerCase().contains(needle) ||
                                        needle.contains(x.name.toLowerCase()),
                                  ),
                                )
                                .toList();
                            if (scoped.isNotEmpty) more = scoped;
                          }
                          if (more.isEmpty) {
                            return const SizedBox(height: 96);
                          }
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              const SectionHeader(title: 'More albums'),
                              SizedBox(
                                height: 196,
                                child: ListView.separated(
                                  scrollDirection: Axis.horizontal,
                                  padding: AppSpacing.screen,
                                  itemCount: more.length,
                                  separatorBuilder: (_, __) =>
                                      const SizedBox(width: AppSpacing.md),
                                  itemBuilder: (BuildContext c, int i) =>
                                      MediaCard.forAlbum(
                                    album: more[i],
                                    onTap: () => TrackActions.openAlbum(
                                      context,
                                      more[i],
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 96),
                            ],
                          );
                        },
                      ),
                    )
                  else
                    const SliverToBoxAdapter(child: SizedBox(height: 96)),
                ],
            ],
          );
        },
      ),
    );
  }

  List<Widget> _trackSlivers(PlaybackController pc, List<Track> tracks) {
    return <Widget>[
      SliverList.builder(
        itemCount: tracks.length,
        itemBuilder: (BuildContext c, int i) {
          final Track t = tracks[i];
          final bool isCur = pc.currentTrack?.id == t.id;
          return TrackTile(
            track: t,
            index: i,
            isCurrent: isCur,
            isPlaying: isCur && pc.snapshot.isPlaying,
            isLoading: isCur && pc.snapshot.isBuffering,
            onTap: () => TrackActions.playAll(context, tracks, startIndex: i),
            onMenu: () => showTrackActionsSheet(context, t),
          );
        },
      ),
    ];
  }
}
