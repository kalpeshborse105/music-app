import '../../domain/models/track.dart';

/// Client-side guard so a Marathi/Hindi listener never sees Punjabi (etc.)
/// rows that the catalogue/Jio feeds mixed into a shelf.
///
/// Rules (conservative — when in doubt the row is KEPT):
/// 1. Row has an explicit `language`: keep only if it is a wanted language
///    (or not one of the languages we know how to filter).
/// 2. No language: detect non-Latin/Devanagari scripts (Gurmukhi, Tamil, ...).
/// 3. No language/script hint: if the visible text names a known language and
///    none of the wanted ones, drop it.
class LanguageFilter {
  LanguageFilter._();

  static const Set<String> known = <String>{
    'hindi',
    'english',
    'marathi',
    'telugu',
    'tamil',
    'gujarati',
    'punjabi',
    'haryanvi',
    'rajasthani',
    'sanskrit',
    'bhojpuri',
    'bengali',
    'kannada',
    'malayalam',
    'odia',
    'assamese',
  };

  /// Normalised wanted-language set from a CSV like `marathi,hindi`.
  /// Empty set = no filtering.
  static Set<String> parseWants(String? csv) {
    if (csv == null || csv.trim().isEmpty) return const <String>{};
    final Set<String> out = csv
        .toLowerCase()
        .split(',')
        .map((String s) => s.trim())
        .where((String s) => s.isNotEmpty)
        .toSet();
    if (out.contains('all')) return const <String>{};
    return out;
  }

  /// Stable cache/API key: lower-case, de-duplicated, sorted.
  static String normalizeCsv(String? csv) {
    final Set<String> wants = parseWants(csv);
    if (wants.isEmpty) return (csv ?? '').trim().toLowerCase();
    final List<String> list = wants.toList()..sort();
    return list.join(',');
  }

  static String? _scriptLanguage(String text) {
    for (final int r in text.runes) {
      if (r >= 0x0A00 && r <= 0x0A7F) return 'punjabi'; // Gurmukhi
      if (r >= 0x0A80 && r <= 0x0AFF) return 'gujarati';
      if (r >= 0x0980 && r <= 0x09FF) return 'bengali'; // also assamese
      if (r >= 0x0B00 && r <= 0x0B7F) return 'odia';
      if (r >= 0x0B80 && r <= 0x0BFF) return 'tamil';
      if (r >= 0x0C00 && r <= 0x0C7F) return 'telugu';
      if (r >= 0x0C80 && r <= 0x0CFF) return 'kannada';
      if (r >= 0x0D00 && r <= 0x0D7F) return 'malayalam';
    }
    return null;
  }

  static bool _scriptMatchesWants(String script, Set<String> wants) {
    if (wants.contains(script)) return true;
    if (script == 'bengali' && wants.contains('assamese')) return true;
    return false;
  }

  /// Language-tag check for rows that only carry a raw `language` string
  /// (albums / playlists). Unknown or empty tags are kept.
  static bool tagMatches(String? raw, Set<String> wants) {
    if (wants.isEmpty) return true;
    final String lang = (raw ?? '').trim().toLowerCase();
    if (lang.isEmpty) return true;
    final List<String> knownTags = lang
        .split(RegExp(r'[,/|]'))
        .map((String s) => s.trim())
        .where(known.contains)
        .toList(growable: false);
    if (knownTags.isEmpty) return true;
    return knownTags.any(wants.contains);
  }

  /// True when [track] should be visible for the wanted languages.
  static bool trackMatches(Track track, Set<String> wants) {
    if (wants.isEmpty) return true;

    final String rowLang =
        (track.extra['language']?.toString() ?? '').trim().toLowerCase();
    if (rowLang.isNotEmpty) {
      // Jio sometimes sends compound tags ("hindi, punjabi").
      final List<String> tags = rowLang
          .split(RegExp(r'[,/|]'))
          .map((String s) => s.trim())
          .where((String s) => s.isNotEmpty)
          .toList();
      final List<String> knownTags =
          tags.where(known.contains).toList(growable: false);
      if (knownTags.isNotEmpty) {
        return knownTags.any(wants.contains);
      }
    }

    final String text =
        '${track.title} ${track.album?.title ?? ''} ${track.artistNames}';

    final String? script = _scriptLanguage(text);
    if (script != null && !_scriptMatchesWants(script, wants)) {
      return false;
    }

    final String lower = text.toLowerCase();
    bool namesWanted = false;
    bool namesOther = false;
    for (final String lang in known) {
      if (RegExp('\\b$lang\\b').hasMatch(lower)) {
        if (wants.contains(lang)) {
          namesWanted = true;
        } else {
          namesOther = true;
        }
      }
    }
    if (namesOther && !namesWanted) return false;
    return true;
  }

  static List<Track> filterTracks(List<Track> tracks, String? csv) {
    final Set<String> wants = parseWants(csv);
    if (wants.isEmpty || tracks.isEmpty) return tracks;
    return tracks
        .where((Track t) => trackMatches(t, wants))
        .toList(growable: false);
  }
}
