/// Runtime configuration.
///
/// Secrets are supplied at build time via `--dart-define` so they are never
/// committed. Example:
///
///   flutter run --dart-define=JAMENDO_CLIENT_ID=xxxxxxxx
///
/// Nothing here is a hardcoded production secret. When a value is missing the
/// app degrades gracefully (see [jamendoConfigured]).
class AppConfig {
  AppConfig._();

  /// Public Jamendo client id. Jamendo is an authorized, Creative-Commons
  /// licensed catalogue that explicitly permits streaming via its public API.
  /// A development/demo id is bundled as a fallback so the provider works out
  /// of the box; supply your own for production volume. See README.
  static String jamendoClientId = const String.fromEnvironment(
    'JAMENDO_CLIENT_ID',
    defaultValue: '56d30c95',
  );

  /// Base URL for Jamendo's public API (never hardcoded elsewhere).
  static const String jamendoBaseUrl = 'https://api.jamendo.com/v3.0';

  /// Optional future licensed provider endpoint/key (empty until configured).
  static const String licensedBaseUrl = String.fromEnvironment(
    'LICENSED_BASE_URL',
    defaultValue: '',
  );
  static const String licensedApiKey = String.fromEnvironment(
    'LICENSED_API_KEY',
    defaultValue: '',
  );

  /// Supabase project URL and Publishable/Anon Key
  static String supabaseUrl = const String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: 'https://rotvxnnblkxbqhfcbynt.supabase.co',
  );

  static String supabaseAnonKey = const String.fromEnvironment(
    'SUPABASE_PUBLISHABLE_KEY',
    defaultValue: String.fromEnvironment(
      'SUPABASE_ANON_KEY',
      defaultValue:
          'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InJvdHZ4bm5ibGt4YnFoZmNieW50Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTEwNDQ4MDEsImV4cCI6MjEwNjYyMDgwMX0.F7oTJbsxXifFHU0GKlGvJSA65RSSqB0o0RuwLq26r4Y',
    ),
  );

  /// Official Audius API base URL and application identification
  static const String audiusBaseUrl = 'https://api.audius.co';

  static String audiusAppName = const String.fromEnvironment(
    'AUDIUS_APP_NAME',
    defaultValue: 'KalpkrutBeats',
  );

  static String audiusApiKey = const String.fromEnvironment(
    'AUDIUS_API_KEY',
    defaultValue: '',
  );

  /// Safe fallback Custom Audio Gateway API Base URL.
  /// Production URL should come from Supabase `app_remote_config` (Android/mobile)
  /// or `--dart-define=CUSTOM_API_URL` (Vercel web / release builds).
  static const String defaultCustomApiUrl =
      'https://kalpkrut-beats-music-api.onrender.com';

  static const Set<String> obsoleteCustomApiHosts = <String>{
    'music-api-tq5i.onrender.com',
  };

  /// Raw build-time `--dart-define=CUSTOM_API_URL` value (empty when omitted).
  static const String buildTimeCustomApiUrl = String.fromEnvironment(
    'CUSTOM_API_URL',
    defaultValue: '',
  );

  static bool get hasBuildTimeCustomApiUrl =>
      isValidCustomApiUrl(buildTimeCustomApiUrl);

  /// Custom Audio Gateway API Base URL (resolved dynamically at startup).
  static String customApiUrl = hasBuildTimeCustomApiUrl
      ? normalizeCustomApiUrl(buildTimeCustomApiUrl)
      : defaultCustomApiUrl;

  /// Diagnostic label showing where [customApiUrl] was resolved from.
  static String customApiUrlSource =
      hasBuildTimeCustomApiUrl ? 'dart-define' : 'fallback';

  static String normalizeCustomApiUrl(String raw) {
    return raw.trim().replaceAll(RegExp(r'/+$'), '');
  }

  static bool isObsoleteCustomApiUrl(String? raw) {
    if (raw == null || raw.trim().isEmpty) return false;
    final Uri? uri = Uri.tryParse(raw.trim());
    if (uri == null) return false;
    final String host = uri.host.toLowerCase();
    return obsoleteCustomApiHosts.contains(host);
  }

  static bool isValidCustomApiUrl(String? raw) {
    if (raw == null) return false;
    final String cleaned = normalizeCustomApiUrl(raw);
    if (cleaned.isEmpty) return false;
    final Uri? uri = Uri.tryParse(cleaned);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return false;
    final String scheme = uri.scheme.toLowerCase();
    if (scheme != 'https' && scheme != 'http') return false;
    if (isObsoleteCustomApiUrl(cleaned)) return false;
    return true;
  }

  static bool setResolvedCustomApiUrl(String raw, {required String source}) {
    if (!isValidCustomApiUrl(raw)) return false;
    customApiUrl = normalizeCustomApiUrl(raw);
    customApiUrlSource = source;
    return true;
  }

  /// Google Cloud **Web** OAuth Client ID (public, optional in app).
  /// Supabase Dashboard holds Client ID + Secret for browser OAuth.
  /// Client **secret** must never be shipped in the APK / .env used by mobile.
  static String googleWebClientId = const String.fromEnvironment(
    'GOOGLE_WEB_CLIENT_ID',
    defaultValue:
        '986422322069-su7f5uvackoutj3ar8679fbrrkmmqo7q.apps.googleusercontent.com',
  );

  /// Load environment from .env if available.
  /// Never lets a bundled `.env` override an explicit `--dart-define=CUSTOM_API_URL`
  /// or replace it with an obsolete host.
  static void loadFromEnv(Map<String, String> env) {
    if (!hasBuildTimeCustomApiUrl && env.containsKey('CUSTOM_API_URL')) {
      setResolvedCustomApiUrl(env['CUSTOM_API_URL'] ?? '', source: 'env');
    }
    if (env.containsKey('SUPABASE_URL') && env['SUPABASE_URL']!.isNotEmpty) {
      supabaseUrl = env['SUPABASE_URL']!;
    }
    if (env.containsKey('SUPABASE_PUBLISHABLE_KEY') &&
        env['SUPABASE_PUBLISHABLE_KEY']!.isNotEmpty) {
      supabaseAnonKey = env['SUPABASE_PUBLISHABLE_KEY']!;
    } else if (env.containsKey('SUPABASE_ANON_KEY') &&
        env['SUPABASE_ANON_KEY']!.isNotEmpty) {
      supabaseAnonKey = env['SUPABASE_ANON_KEY']!;
    }
    if (env.containsKey('AUDIUS_API_KEY') &&
        env['AUDIUS_API_KEY']!.isNotEmpty) {
      audiusApiKey = env['AUDIUS_API_KEY']!;
    }
    if (env.containsKey('AUDIUS_APP_NAME') &&
        env['AUDIUS_APP_NAME']!.isNotEmpty) {
      audiusAppName = env['AUDIUS_APP_NAME']!;
    }
    if (env.containsKey('JAMENDO_CLIENT_ID') &&
        env['JAMENDO_CLIENT_ID']!.isNotEmpty) {
      jamendoClientId = env['JAMENDO_CLIENT_ID']!;
    }
    if (env.containsKey('GOOGLE_WEB_CLIENT_ID') &&
        env['GOOGLE_WEB_CLIENT_ID']!.isNotEmpty) {
      googleWebClientId = env['GOOGLE_WEB_CLIENT_ID']!;
    }
  }

  /// Whether Supabase is configured
  static bool get supabaseConfigured =>
      supabaseUrl.trim().isNotEmpty && supabaseAnonKey.trim().isNotEmpty;

  /// Privacy: analytics off by default (opt-in only).
  static const bool analyticsDefaultEnabled = false;

  /// Whether the Jamendo provider has a usable key.
  static bool get jamendoConfigured => jamendoClientId.trim().isNotEmpty;

  /// Whether the licensed provider is configured.
  static bool get licensedConfigured =>
      licensedBaseUrl.trim().isNotEmpty && licensedApiKey.trim().isNotEmpty;
}
