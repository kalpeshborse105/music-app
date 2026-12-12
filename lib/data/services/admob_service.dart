import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

import '../../core/utils/logger.dart';

/// Which production banner unit to request.
enum AdBannerPlacement {
  /// Persistent shell above mini-player — Beats Banner_2.
  shell,

  /// Full player below cover — beats_banner_home.
  player,
}

/// Which production native unit to request.
enum AdNativePlacement {
  /// Home mid-feed — beats_native_home.
  home,

  /// Playlist / track list mid — native_playlist_list.
  playlist,
}

/// Central Google AdMob manager for Kalpkrut Beats.
///
/// Debug/profile builds always use Google sample test units.
/// Release builds use Kalpkrut production units.
class AdMobService {
  AdMobService._();
  static final AdMobService instance = AdMobService._();

  bool _initialized = false;
  Future<void>? _initFuture;

  static const bool _isRelease = kReleaseMode;

  /// While AdMob payment / account verify is pending, build with:
  /// `--dart-define=ADMOB_TEST=true` to confirm fill using Google sample units.
  static const bool _forceTestAds = bool.fromEnvironment(
    'ADMOB_TEST',
    defaultValue: false,
  );

  // ---- Production Unit IDs (Kalpkrut Beats) — docs/ADMOB_UNITS_SETUP.md ----
  static const String _prodAppId = 'ca-app-pub-4362362303618297~5047649758';
  static const String _prodBannerShellId =
      'ca-app-pub-4362362303618297/3259355517';
  static const String _prodBannerHomeId =
      'ca-app-pub-4362362303618297/5870078159';
  static const String _prodInterstitialId =
      'ca-app-pub-4362362303618297/3651556033';
  /// beats_native_home — Home mid-feed.
  static const String _prodNativeHomeId =
      'ca-app-pub-4362362303618297/6245800878';
  /// native_playlist_list — track/playlist lists.
  static const String _prodNativePlaylistId =
      'ca-app-pub-4362362303618297/2185874587';

  static const String _testBannerId = 'ca-app-pub-3940256099942544/9214589741';
  static const String _testInterstitialId =
      'ca-app-pub-3940256099942544/1033173712';
  static const String _testNativeId = 'ca-app-pub-3940256099942544/2247696110';

  static const Duration _interstitialCooldown = Duration(minutes: 8);

  InterstitialAd? _interstitialAd;
  bool _isInterstitialLoading = false;
  DateTime? _lastInterstitialShownAt;
  bool _interstitialShownThisSession = false;

  /// When true, shell banner should unload so only the player banner is active.
  final ValueNotifier<bool> playerRouteOpen = ValueNotifier<bool>(false);

  /// Depth of modal sheets / dialogs. Android AdMob PlatformViews punch through
  /// Flutter overlays — dispose all banners while depth > 0.
  final ValueNotifier<int> modalOverlayDepth = ValueNotifier<int>(0);

  bool get bannersBlockedByOverlay => modalOverlayDepth.value > 0;

  void pushModalOverlay() {
    modalOverlayDepth.value = modalOverlayDepth.value + 1;
  }

  void popModalOverlay() {
    if (modalOverlayDepth.value > 0) {
      modalOverlayDepth.value = modalOverlayDepth.value - 1;
    }
  }

  /// Run a modal and keep banners hidden for its full lifetime (incl. errors).
  Future<T?> runWithBannerOverlayGuard<T>(Future<T?> Function() open) async {
    pushModalOverlay();
    try {
      return await open();
    } finally {
      popModalOverlay();
    }
  }

  String get appId => _prodAppId;

  bool get usingTestAdUnits => _forceTestAds || !_isRelease;

  bool get isSupported => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  bool get isInitialized => _initialized;

  String nativeAdUnitIdFor(AdNativePlacement placement) {
    if (!isSupported) return '';
    if (usingTestAdUnits) return _testNativeId;
    switch (placement) {
      case AdNativePlacement.home:
        return _prodNativeHomeId;
      case AdNativePlacement.playlist:
        return _prodNativePlaylistId;
    }
  }

  String get nativeHomeAdUnitId =>
      nativeAdUnitIdFor(AdNativePlacement.home);

  String get nativePlaylistAdUnitId =>
      nativeAdUnitIdFor(AdNativePlacement.playlist);

  String bannerAdUnitIdFor(AdBannerPlacement placement) {
    if (!isSupported) return '';
    if (usingTestAdUnits) return _testBannerId;
    switch (placement) {
      case AdBannerPlacement.shell:
        return _prodBannerShellId;
      case AdBannerPlacement.player:
        return _prodBannerHomeId;
    }
  }

  /// Back-compat: shell unit.
  String get bannerAdUnitId => bannerAdUnitIdFor(AdBannerPlacement.shell);

  String get interstitialAdUnitId {
    if (!isSupported) return '';
    return usingTestAdUnits ? _testInterstitialId : _prodInterstitialId;
  }

  /// One shared init Future — concurrent callers all await the same operation.
  Future<void> initialize() {
    if (!isSupported) return Future<void>.value();
    if (_initialized) return Future<void>.value();
    return _initFuture ??= _doInitialize();
  }

  Future<void> _doInitialize() async {
    try {
      await _gatherConsentIfNeeded();
      final bool canRequestAds =
          await ConsentInformation.instance.canRequestAds();
      if (!canRequestAds) {
        Logger.warn(
          'AdMob init deferred: consent does not allow ad requests yet',
        );
        // Allow a later retry after consent changes.
        _initFuture = null;
        return;
      }
      final InitializationStatus status = await MobileAds.instance.initialize();
      // Mute *ad* audio only (video/banner creatives). just_audio music volume
      // is independent — this does not pause or seek playback.
      try {
        await MobileAds.instance.setAppMuted(true);
        await MobileAds.instance.setAppVolume(0.0);
      } catch (e) {
        Logger.warn('AdMob mute defaults skipped', error: e);
      }
      _initialized = true;
      Logger.info(
        'Google Mobile Ads SDK initialized (ads muted): '
        '${status.adapterStatuses.keys.join(", ")}',
      );
      loadInterstitialAd();
    } catch (e) {
      Logger.warn('Failed to initialize Google Mobile Ads SDK', error: e);
      _initFuture = null; // allow retry
      rethrow;
    }
  }

  Future<void> _gatherConsentIfNeeded() async {
    final Completer<void> done = Completer<void>();
    final ConsentRequestParameters params = ConsentRequestParameters();
    ConsentInformation.instance.requestConsentInfoUpdate(
      params,
      () async {
        try {
          await ConsentForm.loadAndShowConsentFormIfRequired((FormError? error) {
            if (error != null) {
              Logger.warn('UMP consent form: ${error.message}');
            }
          });
        } catch (e) {
          Logger.warn('UMP consent skipped', error: e);
        } finally {
          if (!done.isCompleted) done.complete();
        }
      },
      (FormError error) {
        Logger.warn('UMP consent info update failed: ${error.message}');
        if (!done.isCompleted) done.complete();
      },
    );
    await done.future.timeout(
      const Duration(seconds: 8),
      onTimeout: () {},
    );
  }

  void loadInterstitialAd() {
    if (!isSupported ||
        !_initialized ||
        _isInterstitialLoading ||
        _interstitialAd != null) {
      return;
    }
    _isInterstitialLoading = true;
    InterstitialAd.load(
      adUnitId: interstitialAdUnitId,
      request: const AdRequest(),
      adLoadCallback: InterstitialAdLoadCallback(
        onAdLoaded: (InterstitialAd ad) {
          _interstitialAd = ad;
          _isInterstitialLoading = false;
          ad.fullScreenContentCallback = FullScreenContentCallback(
            onAdDismissedFullScreenContent: (InterstitialAd ad) {
              ad.dispose();
              _interstitialAd = null;
              loadInterstitialAd();
            },
            onAdFailedToShowFullScreenContent:
                (InterstitialAd ad, AdError error) {
              ad.dispose();
              _interstitialAd = null;
              loadInterstitialAd();
            },
          );
        },
        onAdFailedToLoad: (LoadAdError error) {
          _interstitialAd = null;
          _isInterstitialLoading = false;
          Logger.warn('Interstitial ad failed to load: ${error.message}');
        },
      ),
    );
  }

  /// Never call while audio/radio is actively playing.
  bool maybeShowInterstitialAtNaturalTransition({
    required bool audioIsPlaying,
  }) {
    if (audioIsPlaying) return false;
    if (!_initialized) {
      unawaited(initialize());
      return false;
    }
    if (_interstitialAd == null) {
      loadInterstitialAd();
      return false;
    }
    if (_interstitialShownThisSession) {
      final DateTime? last = _lastInterstitialShownAt;
      if (last != null &&
          DateTime.now().difference(last) < _interstitialCooldown) {
        return false;
      }
    }

    final InterstitialAd ad = _interstitialAd!;
    _interstitialAd = null;
    _interstitialShownThisSession = true;
    _lastInterstitialShownAt = DateTime.now();
    ad.show();
    return true;
  }
}
