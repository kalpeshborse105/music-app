import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../domain/playback/playback_controller.dart';
import '../../state/library_controller.dart';
import '../screens/player_screen.dart';
import '../services/track_actions.dart';
import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';
import 'artwork.dart';
import 'glass_card.dart';
import 'now_playing_bars.dart';

/// Stitch Nocturnal Floating MiniPlayer with glassmorphism, animated soundbars,
/// and gradient micro-progress bar.
class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key});

  @override
  Widget build(BuildContext context) {
    final PlaybackController pc = context.read<PlaybackController>();
    final String? trackId = context.select<PlaybackController, String?>(
      (PlaybackController p) => p.isMiniPlayerDismissed ? null : p.currentTrack?.id,
    );
    final bool isPlaying = context.select<PlaybackController, bool>(
      (PlaybackController p) => p.isPlaying,
    );
    final bool isBuffering = context.select<PlaybackController, bool>(
      (PlaybackController p) => p.snapshot.isBuffering,
    );
    final track = pc.currentTrack;
    if (trackId == null || track == null) return const SizedBox.shrink();

    final LibraryController library = context.watch<LibraryController>();
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final bool liked = library.isLiked(track.id);

    void openPlayer() {
      Navigator.of(context).push(
        PageRouteBuilder<void>(
          pageBuilder: (_, Animation<double> a, Animation<double> sa) =>
              const PlayerScreen(),
          transitionsBuilder: (
            _,
            Animation<double> a,
            Animation<double> sa,
            Widget child,
          ) {
            return FadeTransition(
              opacity: a,
              child: SlideTransition(
                position: Tween<Offset>(
                  begin: const Offset(0, 0.08),
                  end: Offset.zero,
                ).animate(
                  CurvedAnimation(parent: a, curve: Curves.easeOutCubic),
                ),
                child: child,
              ),
            );
          },
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: 4),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragEnd: (DragEndDetails details) {
          if (details.primaryVelocity != null && details.primaryVelocity! < -180) {
            openPlayer();
          }
        },
        onHorizontalDragEnd: (DragEndDetails details) {
          final double? v = details.primaryVelocity;
          if (v != null) {
            if (v < -200) {
              pc.next();
            } else if (v > 200) {
              pc.previous();
            }
          }
        },
        child: EchoGlassCard(
          onTap: openPlayer,
          padding: EdgeInsets.zero,
          borderRadius: AppSpacing.radiusLg,
          blurSigma: 24,
          backgroundColor: isDark
              ? AppColors.surfaceContainerHigh.withValues(alpha: 0.88)
              : AppColors.lightSurface.withValues(alpha: 0.92),
          borderColor: isDark ? AppColors.borderHighlight : AppColors.lightBorder,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.sm,
                ),
                child: Row(
                  children: <Widget>[
                    Hero(
                      tag: 'player_art_${track.id}',
                      child: Artwork(
                        url: track.artworkUrl,
                        size: 42,
                        radius: AppSpacing.radiusSm,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Flexible(
                                child: Text(
                                  track.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 14,
                                    color: context.textPrimary,
                                  ),
                                ),
                              ),
                              if (isPlaying) ...<Widget>[
                                const SizedBox(width: 6),
                                NowPlayingBars(
                                  size: 13,
                                  color: isDark
                                      ? AppColors.secondary
                                      : AppColors.lightSecondaryAccent,
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 1),
                          Text(
                            track.artistNames,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: context.textSecondary,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      iconSize: 20,
                      padding: EdgeInsets.zero,
                      constraints:
                          const BoxConstraints(minWidth: 30, minHeight: 36),
                      icon: Icon(
                        liked
                            ? Icons.favorite_rounded
                            : Icons.favorite_border_rounded,
                        color: liked ? AppColors.tertiary : context.textSecondary,
                      ),
                      onPressed: () => TrackActions.toggleFavorite(context, track),
                      tooltip: liked ? 'Unlike' : 'Like',
                    ),
                    IconButton(
                      iconSize: 21,
                      padding: EdgeInsets.zero,
                      constraints:
                          const BoxConstraints(minWidth: 32, minHeight: 36),
                      icon: Icon(
                        Icons.skip_previous_rounded,
                        color: context.textSecondary,
                      ),
                      onPressed: pc.previous,
                      tooltip: 'Previous track',
                    ),
                    const SizedBox(width: 2),
                    Material(
                      color: isDark
                          ? AppColors.primary
                          : AppColors.lightPrimaryAccent,
                      shape: const CircleBorder(),
                      elevation: 3,
                      shadowColor: (isDark
                              ? AppColors.primary
                              : AppColors.lightPrimaryAccent)
                          .withValues(alpha: 0.4),
                      child: InkWell(
                        onTap: pc.togglePlayPause,
                        customBorder: const CircleBorder(),
                        child: Container(
                          width: 38,
                          height: 38,
                          alignment: Alignment.center,
                          child: isBuffering
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                    color: Colors.white,
                                  ),
                                )
                              : Icon(
                                  isPlaying
                                      ? Icons.pause_rounded
                                      : Icons.play_arrow_rounded,
                                  color: Colors.white,
                                  size: 22,
                                ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 2),
                    IconButton(
                      iconSize: 21,
                      padding: EdgeInsets.zero,
                      constraints:
                          const BoxConstraints(minWidth: 32, minHeight: 36),
                      icon: Icon(
                        Icons.skip_next_rounded,
                        color: context.textSecondary,
                      ),
                      onPressed: pc.next,
                      tooltip: 'Next track',
                    ),
                    IconButton(
                      iconSize: 18,
                      padding: EdgeInsets.zero,
                      constraints:
                          const BoxConstraints(minWidth: 28, minHeight: 36),
                      icon: Icon(
                        Icons.close_rounded,
                        color: context.textMuted,
                      ),
                      onPressed: () => pc.dismissMiniPlayer(),
                      tooltip: 'Stop & close player',
                    ),
                  ],
                ),
              ),
              // Isolated progress strip — ticks do not rebuild the rest of Home.
              ValueListenableBuilder<PlaybackProgress>(
                valueListenable: pc.progress,
                builder: (BuildContext context, PlaybackProgress prog, _) {
                  final Duration duration = prog.duration > Duration.zero
                      ? prog.duration
                      : track.duration;
                  final double fraction = duration.inMilliseconds > 0
                      ? (prog.position.inMilliseconds / duration.inMilliseconds)
                          .clamp(0.0, 1.0)
                      : 0.0;
                  return Container(
                    height: 2.2,
                    width: double.infinity,
                    color: isDark
                        ? AppColors.surfaceContainerLowest
                        : AppColors.lightBorder,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FractionallySizedBox(
                        widthFactor: fraction,
                        child: Container(
                          decoration: const BoxDecoration(
                            gradient: AppColors.heroGradient,
                            borderRadius: BorderRadius.all(Radius.circular(2)),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
