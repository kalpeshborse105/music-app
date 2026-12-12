import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

import '../../core/utils/logger.dart';
import '../../data/services/admob_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';

/// Collapsible AdMob native (template) card — takes no space until loaded.
class AdMobNativeCard extends StatefulWidget {
  final AdNativePlacement placement;
  final EdgeInsetsGeometry margin;

  /// Small template target height for in-feed shelves.
  static const double smallHeight = 120;

  const AdMobNativeCard({
    super.key,
    this.placement = AdNativePlacement.home,
    this.margin = const EdgeInsets.symmetric(
      horizontal: AppSpacing.lg,
      vertical: AppSpacing.sm,
    ),
  });

  @override
  State<AdMobNativeCard> createState() => _AdMobNativeCardState();
}

class _AdMobNativeCardState extends State<AdMobNativeCard>
    with WidgetsBindingObserver {
  NativeAd? _nativeAd;
  bool _isLoaded = false;
  bool _loadStarted = false;
  bool _isLoading = false;
  bool _appVisible = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AdMobService.instance.modalOverlayDepth
        .addListener(_onPlacementPolicyChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loadStarted) {
      _loadStarted = true;
      _loadNative();
    }
  }

  void _onPlacementPolicyChanged() {
    if (!mounted) return;
    if (_shouldSuppressLoad) {
      _disposeAd();
    } else if (!_isLoaded && _loadStarted && _appVisible) {
      _loadNative();
    }
  }

  bool get _shouldSuppressLoad {
    if (AdMobService.instance.bannersBlockedByOverlay) return true;
    return !_appVisible;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _appVisible = false;
    } else if (state == AppLifecycleState.resumed) {
      _appVisible = true;
      if (!_isLoaded && !_isLoading && _loadStarted && !_shouldSuppressLoad) {
        _loadNative();
      }
    }
  }

  Future<void> _loadNative() async {
    if (!mounted || _shouldSuppressLoad) return;
    if (_nativeAd != null || _isLoaded || _isLoading) return;

    final AdMobService admob = AdMobService.instance;
    await admob.initialize();
    if (!mounted || _shouldSuppressLoad) return;

    final String adUnitId = admob.nativeAdUnitIdFor(widget.placement);
    if (adUnitId.isEmpty) return;

    _isLoading = true;
    final NativeAd ad = NativeAd(
      adUnitId: adUnitId,
      request: const AdRequest(),
      listener: NativeAdListener(
        onAdLoaded: (Ad ad) {
          if (!mounted) {
            ad.dispose();
            return;
          }
          setState(() {
            _nativeAd = ad as NativeAd;
            _isLoaded = true;
            _isLoading = false;
          });
          Logger.info(
            'AdMob native loaded (${widget.placement.name})',
          );
        },
        onAdFailedToLoad: (Ad ad, LoadAdError error) {
          Logger.warn(
            'AdMob native failed (${widget.placement.name}): '
            '${error.message}',
          );
          ad.dispose();
          if (mounted) {
            setState(() {
              _nativeAd = null;
              _isLoaded = false;
              _isLoading = false;
            });
          } else {
            _isLoading = false;
          }
        },
      ),
      nativeTemplateStyle: NativeTemplateStyle(
        templateType: TemplateType.small,
        mainBackgroundColor: AppColors.surfaceContainerHigh,
        cornerRadius: 12,
        callToActionTextStyle: NativeTemplateTextStyle(
          textColor: Colors.white,
          backgroundColor: AppColors.primary,
          style: NativeTemplateFontStyle.bold,
          size: 14,
        ),
        primaryTextStyle: NativeTemplateTextStyle(
          textColor: Colors.white,
          style: NativeTemplateFontStyle.bold,
          size: 14,
        ),
        secondaryTextStyle: NativeTemplateTextStyle(
          textColor: AppColors.textSecondaryDark,
          style: NativeTemplateFontStyle.normal,
          size: 12,
        ),
        tertiaryTextStyle: NativeTemplateTextStyle(
          textColor: AppColors.textSecondaryDark,
          style: NativeTemplateFontStyle.normal,
          size: 11,
        ),
      ),
    );
    await ad.load();
  }

  void _disposeAd() {
    _nativeAd?.dispose();
    _nativeAd = null;
    _isLoaded = false;
    _isLoading = false;
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    AdMobService.instance.modalOverlayDepth
        .removeListener(_onPlacementPolicyChanged);
    _nativeAd?.dispose();
    _nativeAd = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_isLoaded || _nativeAd == null) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: widget.margin,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          // Section-style title above the ad (same look as shelf headers).
          const Padding(
            padding: EdgeInsets.only(left: 2, bottom: 6),
            child: Text(
              'Sponsored',
              style: TextStyle(
                fontFamily: 'Plus Jakarta Sans',
                fontSize: 12,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.6,
                color: AppColors.textSecondaryDark,
              ),
            ),
          ),
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: SizedBox(
              height: AdMobNativeCard.smallHeight,
              width: double.infinity,
              child: AdWidget(ad: _nativeAd!),
            ),
          ),
        ],
      ),
    );
  }
}
