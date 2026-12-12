import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

import '../../core/utils/logger.dart';
import '../../data/services/admob_service.dart';
import '../theme/app_spacing.dart';

/// Compact AdMob banner — standard adaptive size (not large), collapses when empty.
///
/// Does not reserve a blank preview box. Does not dispose on brief pause
/// (avoids white reload flashes). Does not touch music audio.
class AdMobBannerCard extends StatefulWidget {
  final EdgeInsetsGeometry margin;
  final AdBannerPlacement placement;

  /// Soft cap — large adaptive units were rendering ~100–150dp and covering UI.
  static const double maxBannerHeight = 60;

  const AdMobBannerCard({
    super.key,
    this.placement = AdBannerPlacement.shell,
    this.margin = const EdgeInsets.symmetric(
      horizontal: AppSpacing.md,
      vertical: 2,
    ),
  });

  @override
  State<AdMobBannerCard> createState() => _AdMobBannerCardState();
}

class _AdMobBannerCardState extends State<AdMobBannerCard>
    with WidgetsBindingObserver {
  BannerAd? _bannerAd;
  bool _isLoaded = false;
  bool _loadStarted = false;
  bool _isLoading = false;
  bool _appVisible = true;
  Orientation? _loadedOrientation;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AdMobService.instance.playerRouteOpen.addListener(_onPlacementPolicyChanged);
    AdMobService.instance.modalOverlayDepth
        .addListener(_onPlacementPolicyChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final Orientation orientation = MediaQuery.orientationOf(context);
    if (!_loadStarted) {
      _loadStarted = true;
      _loadedOrientation = orientation;
      _loadBanner();
      return;
    }
    if (_loadedOrientation != orientation) {
      _loadedOrientation = orientation;
      _reloadForOrientation();
    }
  }

  void _onPlacementPolicyChanged() {
    if (!mounted) return;
    if (_shouldSuppressLoad) {
      _disposeBanner();
    } else if (!_isLoaded && _loadStarted && _appVisible) {
      _loadBanner();
    }
  }

  bool get _shouldSuppressLoad {
    // Modal sheets: hide every banner (PlatformView would cover sheet content).
    if (AdMobService.instance.bannersBlockedByOverlay) return true;
    // Full player owns its optional unit — shell stays down.
    if (widget.placement == AdBannerPlacement.shell &&
        AdMobService.instance.playerRouteOpen.value) {
      return true;
    }
    return !_appVisible;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Keep a loaded banner across brief backgrounding — disposing caused the
    // huge white "Ad" preview flash on resume. Only block *new* requests.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _appVisible = false;
    } else if (state == AppLifecycleState.resumed) {
      _appVisible = true;
      if (!_isLoaded && !_isLoading && _loadStarted && !_shouldSuppressLoad) {
        _loadBanner();
      }
    }
  }

  void _disposeBanner() {
    _bannerAd?.dispose();
    _bannerAd = null;
    _isLoading = false;
    if (mounted) {
      setState(() => _isLoaded = false);
    } else {
      _isLoaded = false;
    }
  }

  Future<void> _reloadForOrientation() async {
    _disposeBanner();
    await _loadBanner();
  }

  Future<void> _loadBanner() async {
    final AdMobService admob = AdMobService.instance;
    if (!admob.isSupported || !mounted || _shouldSuppressLoad) return;
    if (_bannerAd != null || _isLoaded || _isLoading) return;
    _isLoading = true;

    try {
      await admob.initialize();
    } catch (_) {
      _isLoading = false;
      return;
    }
    if (!mounted || !admob.isInitialized || _shouldSuppressLoad) {
      _isLoading = false;
      return;
    }

    final String adUnitId = admob.bannerAdUnitIdFor(widget.placement);
    if (adUnitId.isEmpty) {
      _isLoading = false;
      return;
    }

    // Compact 320×50 only — large/adaptive banners covered Home/player.
    const AdSize size = AdSize.banner;
    if (!mounted || _shouldSuppressLoad) {
      _isLoading = false;
      return;
    }

    final BannerAd banner = BannerAd(
      adUnitId: adUnitId,
      size: size,
      request: const AdRequest(),
      listener: BannerAdListener(
        onAdLoaded: (Ad ad) {
          _isLoading = false;
          if (!mounted || _shouldSuppressLoad) {
            ad.dispose();
            return;
          }
          setState(() {
            _bannerAd = ad as BannerAd;
            _isLoaded = true;
          });
          Logger.info(
            'AdMob banner loaded (${widget.placement.name}) '
            '${size.width}x${size.height}',
          );
        },
        onAdFailedToLoad: (Ad ad, LoadAdError error) {
          _isLoading = false;
          Logger.warn(
            'AdMob banner failed (${widget.placement.name}): '
            '${error.message} (code ${error.code})',
          );
          ad.dispose();
          if (mounted) {
            setState(() {
              _bannerAd = null;
              _isLoaded = false;
            });
          }
        },
      ),
    );

    await banner.load();
  }

  @override
  void dispose() {
    AdMobService.instance.playerRouteOpen
        .removeListener(_onPlacementPolicyChanged);
    AdMobService.instance.modalOverlayDepth
        .removeListener(_onPlacementPolicyChanged);
    WidgetsBinding.instance.removeObserver(this);
    _bannerAd?.dispose();
    _bannerAd = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Collapse completely until a real ad is ready — no grey/white preview box.
    if (!_isLoaded || _bannerAd == null) {
      return const SizedBox.shrink();
    }

    final double h = _bannerAd!.size.height.toDouble().clamp(
      1,
      AdMobBannerCard.maxBannerHeight,
    );
    final double w = _bannerAd!.size.width.toDouble();

    return Padding(
      padding: widget.margin,
      child: SizedBox(
        width: double.infinity,
        height: h,
        child: Center(
          child: SizedBox(
            width: w,
            height: h,
            child: AdWidget(ad: _bannerAd!),
          ),
        ),
      ),
    );
  }
}
