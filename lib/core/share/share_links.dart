import '../../domain/models/album.dart';
import '../../domain/models/artist.dart';
import '../../domain/models/track.dart';
import '../constants/app_constants.dart';

/// Official public share URLs for Kalpkrut Beats (no provider noise in path).
class ShareLinks {
  ShareLinks._();

  static const String host = 'beats.kalpkrutinfotech.com';
  static String get base => AppConstants.officialWebUrl.replaceAll(RegExp(r'/+$'), '');

  static String _cleanId(String raw) {
    String id = raw.trim();
    // Keep full http(s) ids intact (JioSaavn / catalog source URLs).
    if (id.startsWith('http://') || id.startsWith('https://')) {
      return Uri.encodeComponent(id);
    }
    // Strip provider prefixes: custom_api:album:TOKEN → TOKEN
    if (id.contains(':')) {
      final List<String> parts = id.split(':');
      if (parts.length >= 2 &&
          !parts.first.contains('/') &&
          parts.first != 'http' &&
          parts.first != 'https') {
        id = parts.last;
      }
    }
    return Uri.encodeComponent(id);
  }

  static String song(Track track) {
    final String id = track.providerTrackId.isNotEmpty
        ? track.providerTrackId
        : track.id;
    return '$base/song/${_cleanId(id)}';
  }

  static String album(Album album) {
    final String id = album.providerAlbumId.isNotEmpty
        ? album.providerAlbumId
        : album.id;
    return '$base/album/${_cleanId(id)}';
  }

  static String artist(Artist artist) {
    final String id = artist.providerArtistId.isNotEmpty
        ? artist.providerArtistId
        : artist.id;
    return '$base/artist/${_cleanId(id)}';
  }

  static String playlist(String playlistId) {
    return '$base/playlist/${_cleanId(playlistId)}';
  }

  static const String playStoreUrl =
      'https://play.google.com/store/apps/details?id=com.kalpkrut.beats';

  /// Intent URL used by web share pages to open the installed Android app,
  /// with automatic fallback to Google Play Store if not installed.
  static String androidIntent(String httpsUrl) {
    final Uri u = Uri.parse(httpsUrl);
    final String fallback = Uri.encodeComponent(playStoreUrl);
    return 'intent://${u.host}${u.path}'
        '#Intent;scheme=https;package=com.kalpkrut.beats;S.browser_fallback_url=$fallback;end';
  }
}
