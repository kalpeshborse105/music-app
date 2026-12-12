import 'album.dart';
import 'track.dart';

enum MixedReleaseKind { song, album, playlist }

/// One card in the JioSaavn-style "New Releases" shelf (songs, albums and
/// playlists mixed together, already language-wise from the server).
class MixedRelease {
  final MixedReleaseKind kind;
  final String id;
  final String title;
  final String subtitle;
  final String? artworkUrl;
  final String language;

  /// Present for [MixedReleaseKind.song].
  final Track? track;

  /// Present for [MixedReleaseKind.album].
  final Album? album;

  const MixedRelease({
    required this.kind,
    required this.id,
    required this.title,
    required this.subtitle,
    required this.language,
    this.artworkUrl,
    this.track,
    this.album,
  });

  String get badge {
    switch (kind) {
      case MixedReleaseKind.song:
        return 'TRACK';
      case MixedReleaseKind.album:
        return 'ALBUM';
      case MixedReleaseKind.playlist:
        return 'PLAYLIST';
    }
  }
}
