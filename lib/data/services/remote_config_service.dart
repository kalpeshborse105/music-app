import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/config/app_config.dart';
import '../../core/utils/logger.dart';
import 'supabase_service.dart';

/// Resolves the live Python API base URL using Supabase `app_remote_config`
/// so API domain changes do NOT require publishing a new Android APK.
///
/// Uses the existing public Supabase anon client only (never service-role keys).
///
/// Resolution order:
/// - Web: explicit `--dart-define=CUSTOM_API_URL` (Vercel env) → Supabase → cache → safe fallback
/// - Android / mobile: Supabase → cached last working URL → `--dart-define=CUSTOM_API_URL` → safe fallback
class RemoteConfigService {
  RemoteConfigService._();
  static final RemoteConfigService instance = RemoteConfigService._();

  static const String _kTable = 'app_remote_config';
  static const String _kApiBaseUrlKey = 'api_base_url';
  static const String _kCacheKey = 'remote_api_base_url_cache_v1';

  bool _initialized = false;
  String? _cachedUrl;

  String? get cachedApiUrl => _cachedUrl;
  String get resolvedApiUrl => AppConfig.customApiUrl;
  String get source => AppConfig.customApiUrlSource;

  /// Loads cached URL and fetches the latest `api_base_url` from Supabase.
  /// Must run AFTER [SupabaseService.initialize] and BEFORE provider health checks.
  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;

    final String? cached = await _readCachedUrl();
    _cachedUrl = cached;

    // Web builds receive CUSTOM_API_URL from Vercel at build time — honor that
    // explicitly when provided so changing Vercel env + redeploying always takes effect.
    if (kIsWeb && AppConfig.hasBuildTimeCustomApiUrl) {
      AppConfig.setResolvedCustomApiUrl(
        AppConfig.buildTimeCustomApiUrl,
        source: 'dart-define',
      );
      Logger.info(
        '[RemoteConfig] API URL resolved (web dart-define): ${AppConfig.customApiUrl}',
      );
      return;
    }

    // Fetch live value from Supabase (reuses existing SupabaseService client).
    final String? remoteUrl = await _fetchFromSupabase();
    if (remoteUrl != null) {
      final bool applied = AppConfig.setResolvedCustomApiUrl(
        remoteUrl,
        source: 'supabase',
      );
      if (applied) {
        await _writeCachedUrl(AppConfig.customApiUrl);
        Logger.info(
          '[RemoteConfig] API URL resolved (supabase): ${AppConfig.customApiUrl}',
        );
        return;
      }
    }

    // Next: last working cached URL (ignoring obsolete/retired hosts).
    if (cached != null && AppConfig.isValidCustomApiUrl(cached)) {
      AppConfig.setResolvedCustomApiUrl(cached, source: 'cache');
      Logger.info(
        '[RemoteConfig] API URL resolved (cache): ${AppConfig.customApiUrl}',
      );
      return;
    }

    // Next: explicit build-time dart-define.
    if (AppConfig.hasBuildTimeCustomApiUrl) {
      AppConfig.setResolvedCustomApiUrl(
        AppConfig.buildTimeCustomApiUrl,
        source: 'dart-define',
      );
      Logger.info(
        '[RemoteConfig] API URL resolved (dart-define): ${AppConfig.customApiUrl}',
      );
      return;
    }

    // Final safe fallback (never an obsolete dead host).
    if (!AppConfig.isValidCustomApiUrl(AppConfig.customApiUrl)) {
      AppConfig.setResolvedCustomApiUrl(
        AppConfig.defaultCustomApiUrl,
        source: 'fallback',
      );
    }
    Logger.info(
      '[RemoteConfig] API URL resolved (${AppConfig.customApiUrlSource}): ${AppConfig.customApiUrl}',
    );
  }

  /// Refreshes the API base URL from Supabase on demand (e.g. when provider
  /// health check fails). Returns `true` if the resolved URL changed.
  Future<bool> refreshFromSupabase() async {
    final String before = AppConfig.customApiUrl;
    final String? remoteUrl = await _fetchFromSupabase();
    if (remoteUrl == null) return false;
    final bool applied = AppConfig.setResolvedCustomApiUrl(
      remoteUrl,
      source: 'supabase',
    );
    if (!applied) return false;
    await _writeCachedUrl(AppConfig.customApiUrl);
    final bool changed = AppConfig.customApiUrl != before;
    if (changed) {
      Logger.info(
        '[RemoteConfig] API URL updated from Supabase: $before → ${AppConfig.customApiUrl}',
      );
    }
    return changed;
  }

  /// Persist a verified healthy API URL as the last working URL.
  Future<void> markApiUrlHealthy(String url) async {
    if (!AppConfig.isValidCustomApiUrl(url)) return;
    final String normalized = AppConfig.normalizeCustomApiUrl(url);
    if (_cachedUrl == normalized) return;
    await _writeCachedUrl(normalized);
  }

  Future<String?> _fetchFromSupabase() async {
    if (!SupabaseService().isInitialized) return null;
    try {
      final Map<String, dynamic>? row = await SupabaseService()
          .client
          .from(_kTable)
          .select('value')
          .eq('key', _kApiBaseUrlKey)
          .maybeSingle()
          .timeout(const Duration(seconds: 5));
      if (row == null) return null;
      final String raw = (row['value'] ?? '').toString().trim();
      if (!AppConfig.isValidCustomApiUrl(raw)) {
        if (raw.isNotEmpty) {
          Logger.warn(
            '[RemoteConfig] Ignoring invalid/obsolete Supabase api_base_url: $raw',
          );
        }
        return null;
      }
      return AppConfig.normalizeCustomApiUrl(raw);
    } catch (e) {
      // Missing table (before 1-time SQL migration) or offline is non-fatal.
      Logger.warn('[RemoteConfig] Supabase fetch skipped: $e');
      return null;
    }
  }

  Future<String?> _readCachedUrl() async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final String? raw = prefs.getString(_kCacheKey);
      if (raw == null || raw.trim().isEmpty) return null;
      if (!AppConfig.isValidCustomApiUrl(raw)) {
        // Purge obsolete/invalid cached URL so it never poisons startup.
        await prefs.remove(_kCacheKey);
        return null;
      }
      return AppConfig.normalizeCustomApiUrl(raw);
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeCachedUrl(String url) async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kCacheKey, url);
      _cachedUrl = url;
    } catch (_) {}
  }
}
