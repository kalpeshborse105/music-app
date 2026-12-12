import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../data/music_repository.dart';
import '../../domain/models/mixed_release.dart';
import '../../domain/models/playlist.dart';
import '../../domain/models/track.dart';
import '../screens/album_screen.dart';
import '../screens/list_screen.dart';
import '../services/track_actions.dart';
import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';
import 'cards.dart';
import 'state_views.dart';

/// JioSaavn-style "New Releases": songs, albums and playlists mixed in one
/// shelf, fetched for the user's languages only.
///
/// * Shows this language's cached copy instantly when we have one.
/// * Otherwise shows a real loading skeleton (never another language's data)
///   and replaces it as soon as the feed arrives.
class NewReleasesShelf extends StatefulWidget {
  /// CSV of the user's languages, e.g. `marathi,hindi`.
  final String language;

  /// Bumped by Home on pull-to-refresh / resume to re-fetch the feed.
  final int refreshTick;

  const NewReleasesShelf({
    super.key,
    required this.language,
    this.refreshTick = 0,
  });

  @override
  State<NewReleasesShelf> createState() => _NewReleasesShelfState();
}

class _NewReleasesShelfState extends State<NewReleasesShelf>
    with SingleTickerProviderStateMixin {
  List<MixedRelease> _items = const <MixedRelease>[];
  bool _loading = true;
  int _requestId = 0;
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat(reverse: true);

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  @override
  void didUpdateWidget(covariant NewReleasesShelf oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.language != widget.language) {
      _bootstrap();
    } else if (oldWidget.refreshTick != widget.refreshTick) {
      unawaited(_fetch(showLoader: _items.isEmpty));
    }
  }

  void _bootstrap() {
    final MusicRepository repo = context.read<MusicRepository>();
    final List<MixedRelease> cached =
        repo.readNewReleasesMixedCache(language: widget.language);
    setState(() {
      _items = cached; // empty for a never-seen language -> skeleton below
      _loading = cached.isEmpty;
    });
    unawaited(_fetch(showLoader: cached.isEmpty));
  }

  Future<void> _fetch({required bool showLoader}) async {
    final int id = ++_requestId;
    if (showLoader && mounted && !_loading) setState(() => _loading = true);
    final MusicRepository repo = context.read<MusicRepository>();
    List<MixedRelease> fresh = const <MixedRelease>[];
    try {
      fresh = await repo.newReleasesMixed(language: widget.language);
    } catch (_) {}
    // A newer request (language changed) owns the UI now.
    if (!mounted || id != _requestId) return;
    setState(() {
      if (fresh.isNotEmpty) _items = fresh;
      _loading = false;
    });
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  List<Track> get _songQueue => _items
      .where((MixedRelease r) => r.track != null)
      .map((MixedRelease r) => r.track!)
      .toList();

  Future<T?> _withLoader<T>(Future<T?> Function() job) async {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      useRootNavigator: true,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );
    T? result;
    try {
      result = await job();
    } catch (_) {
      result = null;
    }
    if (mounted) Navigator.of(context, rootNavigator: true).pop();
    return result;
  }

  Future<Playlist?> _loadPlaylist(MixedRelease r) {
    final MusicRepository repo = context.read<MusicRepository>();
    return repo.getPlaylist(r.id);
  }

  Future<void> _open(MixedRelease r) async {
    switch (r.kind) {
      case MixedReleaseKind.song:
        await TrackActions.play(context, r.track!, queue: _songQueue);
        break;
      case MixedReleaseKind.album:
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => AlbumScreen(album: r.album!),
          ),
        );
        break;
      case MixedReleaseKind.playlist:
        final Playlist? pl = await _withLoader<Playlist>(
          () => _loadPlaylist(r),
        );
        if (!mounted) return;
        if (pl == null || pl.tracks.isEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('This playlist is unavailable')),
          );
          return;
        }
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) =>
                TrackListScreen(title: r.title, tracks: pl.tracks),
          ),
        );
        break;
    }
  }

  Future<void> _play(MixedRelease r) async {
    switch (r.kind) {
      case MixedReleaseKind.song:
        await TrackActions.play(context, r.track!, queue: _songQueue);
        break;
      case MixedReleaseKind.album:
        final MusicRepository repo = context.read<MusicRepository>();
        final List<Track>? tracks = await _withLoader<List<Track>>(
          () => repo.albumTrackList(r.album!),
        );
        if (!mounted) return;
        if (tracks == null || tracks.isEmpty) {
          _open(r);
          return;
        }
        await TrackActions.playAll(context, tracks);
        break;
      case MixedReleaseKind.playlist:
        final Playlist? pl = await _withLoader<Playlist>(
          () => _loadPlaylist(r),
        );
        if (!mounted) return;
        if (pl == null || pl.tracks.isEmpty) {
          _open(r);
          return;
        }
        await TrackActions.playAll(context, pl.tracks);
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_items.isEmpty && !_loading) return const SizedBox.shrink();
    const double shelfHeight = 215;
    const double cardWidth = 148;
    final bool isDark = Theme.of(context).brightness == Brightness.dark;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        const SectionHeader(title: 'New Releases', topPadding: AppSpacing.sm),
        SizedBox(
          height: shelfHeight,
          child: _items.isEmpty
              ? _skeleton(isDark, cardWidth)
              : ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.lg,
                  ),
                  itemCount: _items.length,
                  separatorBuilder: (_, __) =>
                      const SizedBox(width: AppSpacing.md),
                  itemBuilder: (BuildContext ctx, int i) {
                    final MixedRelease r = _items[i];
                    return MediaCard(
                      title: r.title,
                      subtitle: r.subtitle,
                      imageUrl: r.artworkUrl,
                      fallbackIcon: r.kind == MixedReleaseKind.playlist
                          ? Icons.queue_music_rounded
                          : (r.kind == MixedReleaseKind.album
                              ? Icons.album_rounded
                              : Icons.music_note_rounded),
                      badgeText: r.badge,
                      badgeColor: r.kind == MixedReleaseKind.song
                          ? AppColors.tertiary
                          : AppColors.secondary,
                      width: cardWidth,
                      onTap: () => _open(r),
                      onPlay: () => _play(r),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _skeleton(bool isDark, double cardWidth) {
    final Color base = isDark
        ? AppColors.surfaceContainerHigh
        : const Color(0xFFE3E3E8);
    return AnimatedBuilder(
      animation: _pulse,
      builder: (BuildContext context, _) {
        final double a = 0.45 + 0.4 * _pulse.value;
        Widget box(double w, double h, double r) => Container(
              width: w,
              height: h,
              decoration: BoxDecoration(
                color: base.withValues(alpha: a),
                borderRadius: BorderRadius.circular(r),
              ),
            );
        return ListView.separated(
          scrollDirection: Axis.horizontal,
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          itemCount: 4,
          separatorBuilder: (_, __) => const SizedBox(width: AppSpacing.md),
          itemBuilder: (_, __) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              box(cardWidth, cardWidth, 16),
              const SizedBox(height: 10),
              box(cardWidth * 0.8, 12, 6),
              const SizedBox(height: 6),
              box(cardWidth * 0.5, 10, 6),
            ],
          ),
        );
      },
    );
  }
}
