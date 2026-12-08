import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/share/share_links.dart';

import '../../core/utils/formatters.dart';
import '../../data/music_repository.dart';
import '../../data/services/supabase_service.dart';
import '../../domain/models/catalog_section.dart';
import '../../domain/models/paged_result.dart';
import '../../domain/models/track.dart';
import '../../domain/playback/playback_controller.dart';
import '../../state/library_controller.dart';
import '../services/track_actions.dart';
import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';
import '../widgets/app_sheets.dart';
import '../widgets/cards.dart';
import '../widgets/glass_card.dart';
import '../widgets/inline_ad_slot.dart';
import '../widgets/admob_banner_card.dart';
import '../widgets/language_preference_sheet.dart';
import '../widgets/state_views.dart';
import '../widgets/track_tile.dart';
import '../../domain/models/advertisement.dart';
import '../../domain/models/album.dart';
import '../../domain/models/artist.dart';
import 'album_screen.dart';
import 'app_shell.dart';
import 'artist_screen.dart';
import 'catalog_group_screen.dart';
import 'list_screen.dart';
import '../../core/storage/settings_store.dart';
import '../../data/services/deep_link_service.dart';

/// Home: greeting, trending, and admin-managed catalogue shelves.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  static _HomeScreenState? _activeState;

  static void scrollToTopAndRefresh() {
    _activeState?._onScrollToTop();
  }

  static void resetToDefaultAndRefresh() {
    _activeState?._resetToDefault();
  }

  /// Silent background refresh (no pull UI) — used after warm-up / login.
  static void silentRefreshLatest() {
    _activeState?._silentBackgroundRefresh();
  }

  /// After language Done — reload catalogue + trending for new prefs (no pull).
  static void applyLanguagePreferences() {
    _activeState?._applyLanguagePreferences();
  }

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  /// Home tab re-tap / switch-to-Home: vertical top + horizontal shelves to start + refresh.
  void _resetToDefault() {
    if (!mounted) return;
    setState(() {
      // Bump keys so every horizontal shelf ListView rebuilds at offset 0.
      _shelfEpoch++;
    });
    _onScrollToTop();
  }

  late Future<List<CatalogSection>> _catalogSectionsFuture;
  bool _initialized = false;
  DateTime? _lastResumeCatalogRefreshAt;

  final ScrollController _scrollController = ScrollController();
  final List<Track> _infiniteTracks = <Track>[];
  bool _isLoadingInitial = false;
  bool _isLoadingMore = false;
  bool _hasMore = true;
  int _currentOffset = 0;
  /// Incremented to force horizontal shelves back to the first item.
  int _shelfEpoch = 0;

  @override
  void initState() {
    super.initState();
    HomeScreen._activeState = this;
    WidgetsBinding.instance.addObserver(this);
    _scrollController.addListener(_onScroll);
  }

  AppLifecycleState? _lastLifecycle;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final AppLifecycleState? prev = _lastLifecycle;
    _lastLifecycle = state;
    // Warm reopen after background: reset Home scroll to top (ideal start).
    if (state == AppLifecycleState.resumed &&
        (prev == AppLifecycleState.paused ||
            prev == AppLifecycleState.hidden ||
            prev == AppLifecycleState.detached)) {
      if (_scrollController.hasClients && _scrollController.offset > 0) {
        _scrollController.jumpTo(0);
      }
    }
    if (state != AppLifecycleState.resumed || !_initialized) return;
    final DateTime now = DateTime.now();
    final DateTime? last = _lastResumeCatalogRefreshAt;
    // Debounce: replace disk/RAM catalogue cache when user reopens the app.
    if (last != null && now.difference(last) < const Duration(seconds: 20)) {
      return;
    }
    _lastResumeCatalogRefreshAt = now;
    unawaited(_silentBackgroundRefresh());
  }

  void _onScroll() {
    if (_scrollController.hasClients &&
        _scrollController.position.pixels >=
            _scrollController.position.maxScrollExtent - 400) {
      _loadMore();
    }
  }

  Future<void> _refreshData() async {
    // Never replace the Future with a pending one — that flashed
    // "Loading your music…" on every Home re-tap / pull refresh.
    await _silentBackgroundRefresh();
  }

  Future<void> _applyLanguagePreferences() async {
    if (!mounted) return;
    // Same feel as Home double-tap: top + horizontal shelves reset + refresh.
    setState(() {
      _shelfEpoch++;
      _infiniteTracks.clear();
      _currentOffset = 0;
      _hasMore = true;
    });
    if (_scrollController.hasClients) {
      unawaited(
        _scrollController.animateTo(
          0,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOut,
        ),
      );
    }
    await _silentBackgroundRefresh(reloadTracks: true);
  }

  /// Fetch latest catalogue without blocking or flashing the UI.
  Future<void> _silentBackgroundRefresh({bool reloadTracks = false}) async {
    if (!mounted) return;
    try {
      final MusicRepository repo = context.read<MusicRepository>();
      final LibraryController library = context.read<LibraryController>();
      final String langCsv =
          context.read<SettingsStore>().preferredLanguagesCsv;
      // Bypass disk cache, but do NOT hard-refresh every Jio shelf (that stalls Home).
      List<CatalogSection> fresh = await repo.getCatalogSections(
        forceRefresh: true,
        lang: langCsv,
      );
      // Hydrate empty shelves (TRACK rows + Daily Mix cards) from detail cache
      // so Home never shows a fake count with zero openable tracks.
      final List<CatalogSection> thinShelves = fresh
          .where(
            (CatalogSection s) =>
                s.sourceType != 'artist' &&
                s.items.isEmpty &&
                s.sourceUrl.trim().isNotEmpty,
          )
          .take(8)
          .toList();
      if (thinShelves.isNotEmpty) {
        final List<CatalogSection> hydrated = <CatalogSection>[];
        for (final CatalogSection s in thinShelves) {
          try {
            final CatalogSection? full =
                await repo.getCatalogSectionDetail(s.sectionKey);
            hydrated.add(
              (full != null && full.items.isNotEmpty) ? full : s,
            );
          } catch (_) {
            hydrated.add(s);
          }
        }
        final Map<String, CatalogSection> byKey = <String, CatalogSection>{
          for (final CatalogSection s in hydrated) s.sectionKey: s,
        };
        fresh = fresh
            .map((CatalogSection s) => byKey[s.sectionKey] ?? s)
            .toList();
      }
      if (!mounted) return;
      setState(() {
        _catalogSectionsFuture = Future<List<CatalogSection>>.value(fresh);
      });
      if (reloadTracks || _infiniteTracks.isEmpty) {
        await _loadInitialTracks();
      } else {
        unawaited(_loadInitialTracks(preserveExisting: true));
      }
      unawaited(library.syncWithSupabase());
    } catch (e) {
      debugPrint('[HomeScreen] silent refresh skipped: $e');
    }
  }

  void _onScrollToTop() {
    if (_scrollController.hasClients) {
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeOut,
      );
    }
    _refreshData();
  }

  Future<void> _loadInitialTracks({bool preserveExisting = false}) async {
    if (_isLoadingInitial) return;
    setState(() {
      _isLoadingInitial = true;
      if (!preserveExisting) {
        _currentOffset = 0;
        _hasMore = true;
      }
    });
    try {
      final MusicRepository repo = context.read<MusicRepository>();
      final String langCsv =
          context.read<SettingsStore>().preferredLanguagesCsv;
      final PagedResult<Track> paged = await repo.trendingPaged(
        limit: 20,
        offset: 0,
        language: langCsv,
      );
      if (mounted) {
        setState(() {
          if (paged.items.isNotEmpty) {
            _currentOffset = paged.items.length;
            _infiniteTracks
              ..clear()
              ..addAll(paged.items);
            _hasMore = paged.hasMore || paged.items.isNotEmpty;
          } else if (!preserveExisting && _infiniteTracks.isEmpty) {
            _hasMore = true;
          }
        });
      }
    } catch (e) {
      debugPrint('[HomeScreen] _loadInitialTracks error: $e');
      if (mounted) setState(() => _hasMore = true);
    } finally {
      if (mounted) setState(() => _isLoadingInitial = false);
    }
  }

  Future<void> _loadMore() async {
    if (_isLoadingMore || !_hasMore) return;
    setState(() => _isLoadingMore = true);
    try {
      final MusicRepository repo = context.read<MusicRepository>();
      final String langCsv =
          context.read<SettingsStore>().preferredLanguagesCsv;
      final PagedResult<Track> paged = await repo.trendingPaged(
        limit: 20,
        offset: _currentOffset,
        language: langCsv,
      );
      if (mounted) {
        setState(() {
          if (paged.items.isEmpty) {
            _hasMore = false;
          } else {
            _currentOffset += paged.items.length;
            final Set<String> existingIds = _infiniteTracks
                .map((Track t) => t.id)
                .toSet();
            for (final Track t in paged.items) {
              if (existingIds.add(t.id)) {
                _infiniteTracks.add(t);
              }
            }
            _hasMore = paged.hasMore;
          }
        });
      }
    } catch (e) {
      debugPrint('[HomeScreen] _loadMore error: $e');
    } finally {
      if (mounted) setState(() => _isLoadingMore = false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (HomeScreen._activeState == this) {
      HomeScreen._activeState = null;
    }
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _initialized = true;
      final MusicRepository repo = context.read<MusicRepository>();
      final String langCsv =
          context.read<SettingsStore>().preferredLanguagesCsv;
      // Cache-first: paint local catalogue + last trending page immediately.
      _catalogSectionsFuture = repo.getCatalogSections(
        forceRefresh: false,
        lang: langCsv,
      );
      final List<Track> cachedTrending = repo.readTrendingHomeCache();
      if (cachedTrending.isNotEmpty) {
        _infiniteTracks
          ..clear()
          ..addAll(cachedTrending);
        _currentOffset = cachedTrending.length;
        _hasMore = true;
      }
      _loadInitialTracks(preserveExisting: cachedTrending.isNotEmpty);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _silentBackgroundRefresh();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final MusicRepository repo = context.read<MusicRepository>();
    final LibraryController library = context.watch<LibraryController>();
    final PlaybackController playback = context.watch<PlaybackController>();
    final bool isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      body: Stack(
        children: <Widget>[
          // Bioluminescent ambient glow orbs in dark mode
          if (isDark) ...<Widget>[
            const Positioned(
              top: -40,
              left: -60,
              child: EchoAmbientGlowOrb(
                color: AppColors.primary,
                size: 280,
                blurRadius: 100,
                opacity: 0.16,
              ),
            ),
            const Positioned(
              top: 240,
              right: -80,
              child: EchoAmbientGlowOrb(
                color: AppColors.secondary,
                size: 300,
                blurRadius: 110,
                opacity: 0.14,
              ),
            ),
          ],

          SafeArea(
            bottom: false,
            child: RefreshIndicator(
              color: isDark
                  ? AppColors.secondary
                  : AppColors.lightSecondaryAccent,
              backgroundColor: isDark
                  ? AppColors.surfaceContainerHigh
                  : Colors.white,
              onRefresh: _refreshData,
              child: CustomScrollView(
                controller: _scrollController,
                physics: const AlwaysScrollableScrollPhysics(
                  parent: BouncingScrollPhysics(),
                ),
                slivers: <Widget>[
                  // 1. Header with Brand Mark and Actions
                  SliverToBoxAdapter(child: _buildHeader(context)),

                  // Admin ad: after header, before radio (only if active)
                  const SliverToBoxAdapter(
                    child: InlineAdSlot(
                      placement: Advertisement.placementHomePreRadio,
                    ),
                  ),

                  // Beats Radio Live Banner
                  SliverToBoxAdapter(child: _buildLiveRadioBanner(context)),

                  // Top Festival / Special Hero Banner (if active)
                  SliverToBoxAdapter(
                    child: _buildTopFestivalPosterHero(context),
                  ),

                  // Greeting (no mood / language chips — admin shelves drive Home)
                  SliverToBoxAdapter(
                    child: _buildGreeting(context),
                  ),

                  const SliverToBoxAdapter(
                    child: InlineAdSlot(
                      placement: Advertisement.placementHomePostRecent,
                    ),
                  ),

                  // Admin catalogue shelves (key resets horizontal scroll on Home re-tap)
                  SliverToBoxAdapter(
                    key: ValueKey<String>('home-catalog-$_shelfEpoch'),
                    child: _buildAdminCatalogSections(context, repo),
                  ),

                  // Followed Artists Quick Shelf
                  if (library.followedArtists.isNotEmpty)
                    SliverToBoxAdapter(
                      key: ValueKey<String>('home-followed-$_shelfEpoch'),
                      child: _buildFollowedArtistsBar(context, library, repo),
                    ),

                  // Fresh releases / trending tracks first — then in-feed banner.
                  SliverToBoxAdapter(
                    child: _buildBottomTrendingBlast(context, playback),
                  ),
                  const SliverToBoxAdapter(
                    child: AdMobBannerCard(),
                  ),
                  const SliverToBoxAdapter(child: SizedBox(height: 28)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.sm,
        AppSpacing.lg,
        AppSpacing.xs,
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: <Widget>[
          Row(
            children: <Widget>[
              ClipRRect(
                borderRadius: const BorderRadius.all(Radius.circular(8)),
                child: Image.asset(
                  'assets/icon/app_icon.png',
                  width: 36,
                  height: 36,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => Container(
                    width: 36,
                    height: 36,
                    decoration: const BoxDecoration(
                      gradient: AppColors.heroGradient,
                      borderRadius: BorderRadius.all(Radius.circular(8)),
                    ),
                    child: const Icon(
                      Icons.graphic_eq_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    'Kalpkrut Beats',
                    style: TextStyle(
                      fontFamily: 'Plus Jakarta Sans',
                      fontWeight: FontWeight.w800,
                      fontSize: 18,
                      letterSpacing: -0.4,
                      color: context.textPrimary,
                    ),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.graphic_eq_rounded,
                        size: 11,
                        color: Theme.of(context).brightness == Brightness.dark
                            ? AppColors.secondary
                            : AppColors.lightSecondaryAccent,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        'MUSIC | MOOD | ENJOY',
                        style: TextStyle(
                          fontFamily: 'Inter',
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.8,
                          color: context.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
          Row(
            children: <Widget>[
              if (kIsWeb) ...<Widget>[
                _buildMusicLanguagesChip(context),
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Tooltip(
                    message: 'Get it on Google Play',
                    child: InkWell(
                      onTap: () {
                        launchUrl(
                          Uri.parse(ShareLinks.playStoreUrl),
                          mode: LaunchMode.externalApplication,
                        );
                      },
                      borderRadius: BorderRadius.circular(6),
                      child: Image.asset(
                        'assets/badges/google_play_badge.png',
                        height: 48,
                        fit: BoxFit.contain,
                        filterQuality: FilterQuality.high,
                        semanticLabel: 'Get it on Google Play',
                        errorBuilder: (_, __, ___) => TextButton.icon(
                          onPressed: () {
                            launchUrl(
                              Uri.parse(ShareLinks.playStoreUrl),
                              mode: LaunchMode.externalApplication,
                            );
                          },
                          icon: const Icon(Icons.shop_rounded, size: 18),
                          label: const Text('Get it on Google Play'),
                          style: TextButton.styleFrom(
                            foregroundColor: AppColors.secondary,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
              IconButton(
                icon: const Icon(Icons.search_rounded, size: 22),
                tooltip: 'Search',
                onPressed: () => AppShell.selectTab(context, 1),
              ),
              IconButton(
                icon: const Icon(Icons.notifications_none_rounded, size: 22),
                tooltip: 'Notifications',
                onPressed: () => _showNotificationCenter(context),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildMusicLanguagesChip(BuildContext context) {
    final SettingsStore settings = context.watch<SettingsStore>();
    final List<String> langs = settings.preferredLanguages;
    final String label = langs.isEmpty
        ? 'Music Languages'
        : langs
            .take(3)
            .map(
              (String s) =>
                  s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}',
            )
            .join(', ') +
            (langs.length > 3 ? ', …' : '');
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: TextButton(
        onPressed: () => LanguagePreferenceSheet.showEditor(context),
        style: TextButton.styleFrom(
          foregroundColor: context.textSecondary,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          visualDensity: VisualDensity.compact,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              label,
              style: const TextStyle(
                fontFamily: 'Inter',
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 4),
            const Icon(Icons.keyboard_arrow_down_rounded, size: 18),
          ],
        ),
      ),
    );
  }

  Widget _buildLiveRadioBanner(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        0,
        AppSpacing.lg,
        AppSpacing.sm,
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () {
          AppShell.selectTab(context, 2);
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: <Color>[Color(0xFF2B1842), Color(0xFF132036)],
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
            ),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: AppColors.neonCyan.withValues(alpha: 0.35),
              width: 1,
            ),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: AppColors.electricViolet.withValues(alpha: 0.15),
                blurRadius: 10,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: Row(
            children: <Widget>[
              Container(
                padding: const EdgeInsets.all(8),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    colors: <Color>[Color(0xFFFF9933), Color(0xFF138808)],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.radio_rounded,
                  color: Colors.white,
                  size: 18,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: const <Widget>[
                    Row(
                      children: <Widget>[
                        Text(
                          'BEATS RADIO LIVE',
                          style: TextStyle(
                            color: AppColors.neonCyan,
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.8,
                          ),
                        ),
                        SizedBox(width: 6),
                        Icon(
                          Icons.fiber_manual_record_rounded,
                          color: Colors.redAccent,
                          size: 8,
                        ),
                        SizedBox(width: 3),
                        Text(
                          'LIVE',
                          style: TextStyle(
                            color: Colors.redAccent,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                    SizedBox(height: 2),
                    Text(
                      'Mirchi, private FM & regional live stations',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right_rounded, color: Colors.white70),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showNotificationCenter(BuildContext context) async {
    final bool isDark = context.isDarkMode;
    final MusicRepository repo = context.read<MusicRepository>();
    List<Map<String, dynamic>> notes = <Map<String, dynamic>>[];
    try {
      notes = await repo.fetchNotifications(
        limit: 40,
        userId: SupabaseService().currentUserId,
      );
    } catch (_) {}

    if (!context.mounted) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: isDark
          ? AppColors.surfaceContainerHigh
          : AppColors.lightSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppSpacing.radiusXl),
        ),
      ),
      builder: (BuildContext ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: <Widget>[
                    Text(
                      'Notifications',
                      style: TextStyle(
                        fontFamily: 'Plus Jakarta Sans',
                        fontWeight: FontWeight.w700,
                        fontSize: 18,
                        color: context.textPrimary,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 20),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (notes.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 24),
                    child: Center(
                      child: Text(
                        'No new notifications',
                        style: TextStyle(color: context.textSecondary),
                      ),
                    ),
                  )
                else
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: notes.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemBuilder: (BuildContext _, int i) {
                        final Map<String, dynamic> n = notes[i];
                        final int ts = (n['created_at'] as num?)?.toInt() ?? 0;
                        final String when = ts > 0 ? _formatNotifTime(ts) : '';
                        return InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () {
                            Navigator.pop(ctx);
                            _openNotificationTarget(context, n);
                          },
                          child: _buildNotificationTile(
                            context,
                            title: '${n['title'] ?? 'Update'}',
                            message: '${n['body'] ?? ''}',
                            timestamp: when,
                            icon: Icons.campaign_rounded,
                            color: AppColors.secondary,
                            imageUrl: '${n['image_url'] ?? ''}',
                          ),
                        );
                      },
                    ),
                  ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        );
      },
    );
  }

  String _formatNotifTime(int unix) {
    final DateTime dt = DateTime.fromMillisecondsSinceEpoch(
      unix * 1000,
    ).toLocal();
    final Duration diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inHours < 1) return '${diff.inMinutes}m ago';
    if (diff.inDays < 1) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }

  void _openNotificationTarget(BuildContext context, Map<String, dynamic> n) {
    DeepLinkService.instance.openFromPayload(n);
  }

  Widget _buildNotificationTile(
    BuildContext context, {
    required String title,
    required String message,
    required String timestamp,
    required IconData icon,
    required Color color,
    String imageUrl = '',
  }) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.isDarkMode
            ? AppColors.surfaceContainer
            : AppColors.lightElevatedSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: context.borderColor),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (imageUrl.trim().isNotEmpty)
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.network(
                imageUrl.trim(),
                width: 44,
                height: 44,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(icon, color: color, size: 18),
                ),
              ),
            )
          else
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(icon, color: color, size: 18),
            ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: <Widget>[
                    Text(
                      title,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                    Text(
                      timestamp,
                      style: TextStyle(color: context.textMuted, fontSize: 10),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  message,
                  style: TextStyle(
                    color: context.textSecondary,
                    fontSize: 11.5,
                    height: 1.3,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGreeting(BuildContext context) {
    final bool isDark = context.isDarkMode;

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.xs,
        AppSpacing.lg,
        AppSpacing.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            'DISCOVER & STREAM',
            style: TextStyle(
              fontFamily: 'Inter',
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.2,
              color: isDark
                  ? AppColors.secondary
                  : AppColors.lightSecondaryAccent,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            '${Formatters.greeting()}, ${context.watch<LibraryController>().displayName}',
            style: TextStyle(
              fontFamily: 'Plus Jakarta Sans',
              fontSize: 22,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.5,
              color: context.textPrimary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTopFestivalPosterHero(BuildContext context) {
    return FutureBuilder<List<CatalogSection>>(
      future: _catalogSectionsFuture,
      builder:
          (BuildContext context, AsyncSnapshot<List<CatalogSection>> snapshot) {
            final List<CatalogSection> sections =
                snapshot.data ?? <CatalogSection>[];
            final CatalogSection? festival = sections
                .cast<CatalogSection?>()
                .firstWhere(
                  (CatalogSection? s) =>
                      s != null &&
                      s.isBanner &&
                      s.isCampaignActive &&
                      s.isEnabled,
                  orElse: () => null,
                );
            if (festival == null) return const SizedBox.shrink();

            return _buildFestivalHeroBanner(context, festival);
          },
    );
  }

  Widget _buildFestivalHeroBanner(BuildContext context, CatalogSection banner) {
    final bool isDark = context.isDarkMode;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.sm,
        AppSpacing.lg,
        AppSpacing.md,
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () {
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => TrackListScreen(
                title: banner.displayTitle,
                tracks: banner.items,
              ),
            ),
          );
        },
        child: Container(
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: isDark
                  ? <Color>[
                      AppColors.primary.withValues(alpha: 0.35),
                      const Color(0xFF1B1B26),
                    ]
                  : <Color>[
                      AppColors.primary.withValues(alpha: 0.15),
                      Colors.white,
                    ],
            ),
            border: Border.all(
              color: AppColors.primary.withValues(alpha: 0.4),
              width: 1.2,
            ),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: AppColors.primary.withValues(alpha: 0.15),
                blurRadius: 16,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            children: <Widget>[
              // Artwork
              ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child:
                    banner.effectiveArtworkUrl != null &&
                        banner.effectiveArtworkUrl!.isNotEmpty
                    ? Image.network(
                        banner.effectiveArtworkUrl!,
                        width: 80,
                        height: 80,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => Container(
                          width: 80,
                          height: 80,
                          color: AppColors.primary.withValues(alpha: 0.2),
                          child: Icon(
                            Icons.celebration_rounded,
                            color: isDark
                                ? AppColors.primaryLight
                                : AppColors.lightPrimaryAccent,
                            size: 36,
                          ),
                        ),
                      )
                    : Container(
                        width: 80,
                        height: 80,
                        color: AppColors.primary.withValues(alpha: 0.2),
                        child: Icon(
                          Icons.celebration_rounded,
                          color: isDark
                              ? AppColors.primaryLight
                              : AppColors.lightPrimaryAccent,
                          size: 36,
                        ),
                      ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Flexible(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.primary.withValues(alpha: 0.25),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: isDark
                                    ? AppColors.primary
                                    : AppColors.lightPrimaryAccent,
                                width: 0.8,
                              ),
                            ),
                            child: Text(
                              (banner.subtitle != null &&
                                      banner.subtitle!.isNotEmpty)
                                  ? banner.subtitle!.toUpperCase()
                                  : (banner.displayGroup.isNotEmpty
                                        ? banner.displayGroup.toUpperCase()
                                        : 'FEATURED SPOTLIGHT'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.6,
                                color: isDark
                                    ? AppColors.primaryLight
                                    : AppColors.lightPrimaryAccent,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      banner.displayTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: 'Plus Jakarta Sans',
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: context.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      banner.items.isNotEmpty
                          ? '${banner.items.length} songs • ${banner.language.toUpperCase()} • Curated for you'
                          : '${banner.language.toUpperCase()} • Curated for you',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: context.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.tonal(
                style: FilledButton.styleFrom(
                  shape: const CircleBorder(),
                  padding: const EdgeInsets.all(12),
                  backgroundColor: AppColors.primary,
                  foregroundColor: Colors.white,
                ),
                onPressed: () {
                  if (banner.items.isNotEmpty) {
                    TrackActions.play(
                      context,
                      banner.items.first,
                      queue: banner.items,
                    );
                  }
                },
                child: const Icon(Icons.play_arrow_rounded, size: 24),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPickedForYouLoading(BuildContext context) {
    return const _MadeForYouSkeleton();
  }

  Widget _buildAdminCatalogSections(
    BuildContext context,
    MusicRepository repo,
  ) {
    return FutureBuilder<List<CatalogSection>>(
      future: _catalogSectionsFuture,
      builder: (BuildContext context, AsyncSnapshot<List<CatalogSection>> snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData) {
          return _buildPickedForYouLoading(context);
        }
        final List<CatalogSection> sections =
            snapshot.data ?? <CatalogSection>[];
        if (sections.isEmpty) {
          return const SizedBox.shrink();
        }

        // Regular non-banner sections — sort by admin position first
        final List<CatalogSection> regularSections = sections
            .where(
              (CatalogSection s) =>
                  (!s.isBanner || !s.isCampaignActive) && s.isEnabled,
            )
            .toList()
          ..sort(
            (CatalogSection a, CatalogSection b) =>
                a.position.compareTo(b.position),
          );

        // Group by displayGroup; Home order = admin ↑↓ via min(position) per group
        final Map<String, List<CatalogSection>> grouped =
            <String, List<CatalogSection>>{};
        for (final CatalogSection sec in regularSections) {
          final String g = sec.displayGroup.trim().isEmpty
              ? 'More'
              : sec.displayGroup.trim();
          grouped.putIfAbsent(g, () => <CatalogSection>[]).add(sec);
        }
        int minPos(List<CatalogSection> list) {
          var m = 1 << 30;
          for (final CatalogSection s in list) {
            if (s.position < m) m = s.position;
          }
          return m;
        }

        Future<void> openSection(CatalogSection section) async {
          CatalogSection resolved = section;
          // List responses are often metadata-only — load real tracks before open.
          if (section.sourceType != 'artist' && section.items.isEmpty) {
            try {
              final CatalogSection? full =
                  await repo.getCatalogSectionDetail(section.sectionKey);
              if (full != null && full.items.isNotEmpty) {
                resolved = full;
              }
            } catch (_) {}
          }
          if (!context.mounted) return;
          final int count = resolved.items.isNotEmpty
              ? resolved.items.length
              : resolved.itemCount;
          final bool isSingleTrack = resolved.sourceType == 'song' ||
              resolved.sourceType == 'track' ||
              (count == 1 &&
                  resolved.sourceType != 'album' &&
                  resolved.sourceType != 'artist');
          if (isSingleTrack && resolved.items.isNotEmpty) {
            TrackActions.play(
              context,
              resolved.items.first,
              queue: resolved.items,
            );
            return;
          }
          if (resolved.sourceType == 'artist') {
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => ArtistScreen(
                  artist: Artist(
                    id: 'custom_api:artist:${resolved.sourceId.isNotEmpty ? resolved.sourceId : resolved.key}',
                    providerId: 'custom_api',
                    providerArtistId: resolved.sourceId.isNotEmpty
                        ? resolved.sourceId
                        : resolved.key,
                    name: resolved.displayTitle,
                    imageUrl:
                        resolved.effectiveArtworkUrl ??
                        (resolved.items.isNotEmpty
                            ? resolved.items.first.artworkUrl
                            : null),
                  ),
                ),
              ),
            );
          } else if (resolved.sourceType == 'album') {
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => AlbumScreen(
                  album: Album(
                    id: 'custom_api:album:${resolved.sourceId.isNotEmpty ? resolved.sourceId : resolved.key}',
                    providerId: 'custom_api',
                    providerAlbumId: resolved.sourceId.isNotEmpty
                        ? resolved.sourceId
                        : resolved.key,
                    title: resolved.displayTitle,
                    artists: resolved.items.isNotEmpty
                        ? resolved.items.first.artists
                        : const <Artist>[],
                    artworkUrl:
                        resolved.effectiveArtworkUrl ??
                        (resolved.items.isNotEmpty
                            ? resolved.items.first.artworkUrl
                            : null),
                    year: resolved.items.isNotEmpty
                        ? int.tryParse(
                            resolved.items.first.extra['year']?.toString() ?? '',
                          )
                        : null,
                  ),
                  initialTracks: resolved.items,
                ),
              ),
            );
          } else {
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => TrackListScreen(
                  title: resolved.displayTitle,
                  tracks: resolved.items,
                ),
              ),
            );
          }
        }

        // Sort groups by lowest shelf position (admin group ↑↓ writes these ranks).
        final List<MapEntry<String, List<CatalogSection>>> groupEntries =
            grouped.entries.toList()
              ..sort(
                (MapEntry<String, List<CatalogSection>> a,
                        MapEntry<String, List<CatalogSection>> b) =>
                    minPos(a.value).compareTo(minPos(b.value)),
              );
        final int midGroup = groupEntries.isEmpty
            ? 0
            : (groupEntries.length / 2).floor().clamp(0, groupEntries.length);

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            // Dynamic Sections grouped by category (Phase 4)
            for (int gi = 0; gi < groupEntries.length; gi++) ...<Widget>[
              if (gi == midGroup && groupEntries.length > 1)
                const InlineAdSlot(
                  placement: Advertisement.placementCatalogMid,
                ),
              Builder(
                builder: (BuildContext ctx) {
                  final MapEntry<String, List<CatalogSection>> entry =
                      groupEntries[gi];
                  final String groupTitle = entry.key;
                  final List<CatalogSection> groupSections = entry.value;

                  // Split TRACK shelves from entity cards inside the same group.
                  // Before: track shelf only if group had exactly 1 section — so
                  // "New Releases (Hindi)" TRACK sat as one card next to playlists.
                  final List<CatalogSection> shelfSections = groupSections;
                  if (shelfSections.isEmpty) {
                    return const SizedBox.shrink();
                  }

                  bool wantsTrackShelf(CatalogSection s) {
                    final String mode = s.displayMode.toLowerCase();
                    return mode == 'tracks' ||
                        mode == 'songs' ||
                        mode == 'song' ||
                        s.sourceType == 'song' ||
                        s.sourceType == 'track';
                  }

                  bool hasPlayableTracks(CatalogSection s) {
                    // Only render a song shelf when we actually have track payloads.
                    // itemCount alone caused empty "New Releases (Hindi)" gaps.
                    return s.items.length > 1;
                  }

                  final List<CatalogSection> trackShelves = shelfSections
                      .where(
                        (CatalogSection s) =>
                            wantsTrackShelf(s) && hasPlayableTracks(s),
                      )
                      .toList();
                  final List<CatalogSection> entitySections = shelfSections
                      .where(
                        (CatalogSection s) =>
                            !(wantsTrackShelf(s) && hasPlayableTracks(s)),
                      )
                      .toList();

                  final bool isArtistGroup = entitySections.isNotEmpty &&
                      entitySections.every(
                        (CatalogSection s) => s.sourceType == 'artist',
                      );
                  final double shelfHeight = isArtistGroup ? 185 : 215;
                  final double cardWidth = isArtistGroup ? 130 : 148;

                  Widget cardForTrack(Track track, List<Track> queue) {
                    return MediaCard(
                      title: track.title,
                      subtitle: track.artistNames,
                      imageUrl: track.artworkUrl,
                      fallbackIcon: Icons.music_note_rounded,
                      badgeText: 'TRACK',
                      badgeColor: AppColors.tertiary,
                      width: cardWidth,
                      onTap: () => TrackActions.play(context, track, queue: queue),
                      onPlay: () => TrackActions.play(context, track, queue: queue),
                    );
                  }

                  Widget cardFor(CatalogSection sec) {
                    // Prefer real track payloads — never show seed/metadata "5 songs".
                    final int count = sec.items.isNotEmpty
                        ? sec.items.length
                        : 0;
                    // Keep playlist cards visible while detail hydrate runs; hide
                    // only when we know there are no tracks and no source to load.
                    if (sec.sourceType != 'artist' &&
                        count <= 0 &&
                        sec.items.isEmpty &&
                        sec.sourceUrl.trim().isEmpty) {
                      return const SizedBox.shrink();
                    }
                    // Never badge a multi-song TRACK shelf as a single TRACK card —
                    // those render above via cardForTrack. Lone 1-song shelves only.
                    final bool isSingleTrack = (sec.sourceType == 'song' ||
                            sec.sourceType == 'track') &&
                        count <= 1;
                    final bool shelfDark = context.isDarkMode;
                    String badge;
                    if (sec.isBanner) {
                      badge = 'SPECIAL';
                    } else if (isSingleTrack) {
                      badge = 'TRACK';
                    } else if (sec.sourceType == 'artist') {
                      badge = 'ARTIST';
                    } else if (sec.sourceType == 'album') {
                      badge = 'ALBUM';
                    } else if (sec.sourceType == 'new_releases') {
                      badge = 'NEW';
                    } else {
                      badge = 'PLAYLIST';
                    }
                    final String subtitle = sec.subtitle ??
                        (isSingleTrack
                            ? (sec.items.isNotEmpty
                                ? sec.items.first.artistNames
                                : 'Single Track')
                            : (sec.sourceType == 'artist'
                                ? 'Artist'
                                : (count > 0 ? '$count songs' : 'Playlist')));
                    return MediaCard(
                      title: sec.displayTitle,
                      subtitle: subtitle,
                      imageUrl: sec.effectiveArtworkUrl ??
                          (sec.items.isNotEmpty
                              ? sec.items.first.artworkUrl
                              : null),
                      fallbackIcon: isSingleTrack
                          ? Icons.music_note_rounded
                          : (sec.sourceType == 'artist'
                              ? Icons.person_rounded
                              : (sec.sourceType == 'album'
                                  ? Icons.album_rounded
                                  : Icons.queue_music_rounded)),
                      circle: sec.sourceType == 'artist',
                      badgeText: badge,
                      badgeColor: sec.isBanner
                          ? (shelfDark
                              ? AppColors.primaryLight
                              : AppColors.lightPrimaryAccent)
                          : (isSingleTrack ? AppColors.tertiary : AppColors.secondary),
                      width: cardWidth,
                      onTap: () {
                        if (isSingleTrack && sec.items.isNotEmpty) {
                          TrackActions.play(
                            context,
                            sec.items.first,
                            queue: sec.items,
                          );
                        } else {
                          openSection(sec);
                        }
                      },
                      onPlay: () async {
                        CatalogSection resolved = sec;
                        if (resolved.items.isEmpty) {
                          try {
                            final CatalogSection? full =
                                await repo.getCatalogSectionDetail(sec.sectionKey);
                            if (full != null && full.items.isNotEmpty) {
                              resolved = full;
                            }
                          } catch (_) {}
                        }
                        if (!context.mounted) return;
                        if (resolved.items.isNotEmpty) {
                          TrackActions.play(
                            context,
                            resolved.items.first,
                            queue: resolved.items,
                          );
                        } else {
                          openSection(sec);
                        }
                      },
                    );
                  }

                  Widget buildTrackShelf(CatalogSection trackSection) {
                    final List<Track> tracks = trackSection.items;
                    final String title = trackSection.displayTitle.isNotEmpty
                        ? trackSection.displayTitle
                        : groupTitle;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        SectionHeader(
                          title: title,
                          topPadding: AppSpacing.sm,
                          actionLabel: tracks.length > 1 ? 'See all' : null,
                          onAction: tracks.isNotEmpty
                              ? () => Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) => TrackListScreen(
                                        title: title,
                                        tracks: tracks,
                                      ),
                                    ),
                                  )
                              : null,
                        ),
                        _buildDoubleRowShelf(
                          context: context,
                          itemCount: tracks.length,
                          rowHeight: shelfHeight,
                          itemWidth: cardWidth,
                          itemBuilder: (BuildContext cardCtx, int i) =>
                              cardForTrack(tracks[i], tracks),
                        ),
                      ],
                    );
                  }

                  Widget buildEntityShelf(List<CatalogSection> sections) {
                    if (sections.isEmpty) return const SizedBox.shrink();
                    final bool artistsOnly = sections.every(
                      (CatalogSection s) => s.sourceType == 'artist',
                    );
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        SectionHeader(
                          title: groupTitle,
                          topPadding: AppSpacing.sm,
                          actionLabel: sections.length > 1 ? 'See all' : null,
                          onAction: sections.length > 1
                              ? () => Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) => CatalogGroupScreen(
                                        groupTitle: groupTitle,
                                        sections: sections,
                                      ),
                                    ),
                                  )
                              : null,
                        ),
                        if (artistsOnly)
                          SizedBox(
                            height: shelfHeight,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.lg,
                              ),
                              itemCount: sections.length,
                              separatorBuilder: (_, __) =>
                                  const SizedBox(width: AppSpacing.md),
                              itemBuilder: (BuildContext cardCtx, int i) =>
                                  cardFor(sections[i]),
                            ),
                          )
                        else
                          _buildDoubleRowShelf(
                            context: context,
                            itemCount: sections.length,
                            rowHeight: shelfHeight,
                            itemWidth: cardWidth,
                            itemBuilder: (BuildContext cardCtx, int i) =>
                                cardFor(sections[i]),
                          ),
                      ],
                    );
                  }

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      for (final CatalogSection ts in trackShelves)
                        buildTrackShelf(ts),
                      if (entitySections.isNotEmpty)
                        buildEntityShelf(entitySections),
                    ],
                  );
                },
              ),
            ],
          ],
        );
      },
    );
  }

  /// Dynamic 2–3 horizontal rows: show all items, split evenly (e.g. 15/15 or 10/10/10).
  Widget _buildDoubleRowShelf({
    required BuildContext context,
    required int itemCount,
    required double rowHeight,
    required double itemWidth,
    required NullableIndexedWidgetBuilder itemBuilder,
  }) {
    if (itemCount <= 0) return const SizedBox.shrink();

    // Decide 1 / 2 / 3 rows from volume; keep each row horizontally scrollable.
    final int rowCount;
    if (itemCount <= 8) {
      rowCount = 1;
    } else if (itemCount <= 24) {
      rowCount = 2;
    } else {
      rowCount = 3;
    }

    final int base = itemCount ~/ rowCount;
    final int rem = itemCount % rowCount;
    final List<int> sizes = <int>[
      for (int r = 0; r < rowCount; r++) base + (r < rem ? 1 : 0),
    ];

    Widget row(int start, int count) {
      return SizedBox(
        height: rowHeight,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          itemCount: count,
          separatorBuilder: (_, __) => const SizedBox(width: AppSpacing.md),
          itemBuilder: (BuildContext ctx, int i) =>
              itemBuilder(ctx, start + i) ?? const SizedBox.shrink(),
        ),
      );
    }

    int start = 0;
    final List<Widget> rows = <Widget>[];
    for (int r = 0; r < rowCount; r++) {
      final int n = sizes[r];
      if (n <= 0) continue;
      if (rows.isNotEmpty) {
        rows.add(const SizedBox(height: AppSpacing.sm));
      }
      rows.add(row(start, n));
      start += n;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: rows,
    );
  }

  Widget _buildFollowedArtistsBar(
    BuildContext context,
    LibraryController library,
    MusicRepository repo,
  ) {
    final List<Artist> artists = library.followedArtists;
    if (artists.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SectionHeader(
          title: 'Artists You Follow',
          subtitle: 'Auto-suggestions and top picks from your favorites',
          trailing: TextButton(
            onPressed: () => AppShell.selectTab(context, 2),
            child: const Text(
              'View All',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
        ),
        SizedBox(
          height: 110,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            itemCount: artists.length,
            separatorBuilder: (_, __) => const SizedBox(width: 14),
            itemBuilder: (BuildContext context, int index) {
              final Artist artist = artists[index];
              return InkWell(
                borderRadius: BorderRadius.circular(40),
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ArtistScreen(artist: artist),
                    ),
                  );
                },
                child: SizedBox(
                  width: 76,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Container(
                        width: 64,
                        height: 64,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: AppColors.heroGradient,
                          boxShadow: <BoxShadow>[
                            BoxShadow(
                              color: AppColors.primary.withValues(alpha: 0.25),
                              blurRadius: 8,
                              offset: const Offset(0, 3),
                            ),
                          ],
                        ),
                        child:
                            artist.imageUrl != null &&
                                artist.imageUrl!.isNotEmpty
                            ? ClipOval(
                                child: Image.network(
                                  artist.imageUrl!,
                                  width: 64,
                                  height: 64,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, __, ___) => Center(
                                    child: Text(
                                      artist.name.isNotEmpty
                                          ? artist.name[0].toUpperCase()
                                          : 'A',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.w800,
                                        fontSize: 22,
                                      ),
                                    ),
                                  ),
                                ),
                              )
                            : Center(
                                child: Text(
                                  artist.name.isNotEmpty
                                      ? artist.name[0].toUpperCase()
                                      : 'A',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w800,
                                    fontSize: 22,
                                  ),
                                ),
                              ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        artist.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  /// Infinite song list after admin catalogue — loads more on scroll.
  Widget _buildBottomTrendingBlast(
    BuildContext context,
    PlaybackController playback,
  ) {
    final List<Track> tracks = _infiniteTracks;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const SizedBox(height: AppSpacing.md),
          SectionHeader(
            title: 'Trending & Fresh Releases',
            subtitle:
                'Auto-suggested mixture of viral hits, top charts & fresh drops',
            topPadding: AppSpacing.sm,
            actionLabel: tracks.isNotEmpty
                ? 'Play All (${tracks.length})'
                : null,
            onAction: tracks.isNotEmpty
                ? () => TrackActions.play(context, tracks.first, queue: tracks)
                : null,
          ),
          const SizedBox(height: 6),
          if (_isLoadingInitial && tracks.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 28),
              child: Center(
                child: SizedBox(
                  width: 28,
                  height: 28,
                  child: CircularProgressIndicator(strokeWidth: 2.4),
                ),
              ),
            )
          else if (tracks.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 20),
              child: Center(
                child: TextButton.icon(
                  onPressed: _loadInitialTracks,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Load songs'),
                ),
              ),
            )
          else
            Column(
              children: <Widget>[
                for (int i = 0; i < tracks.length; i++) ...<Widget>[
                  TrackTile(
                    index: i,
                    track: tracks[i],
                    dense: false,
                    isPlaying: playback.currentTrack?.id == tracks[i].id &&
                        playback.isPlaying,
                    onTap: () =>
                        TrackActions.play(context, tracks[i], queue: tracks),
                    onMenu: () => showTrackActionsSheet(context, tracks[i]),
                  ),
                  if (i < tracks.length - 1)
                    const Divider(height: 1, indent: 64),
                ],
                if (_isLoadingMore)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 20),
                    child: Center(
                      child: SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(strokeWidth: 2.2),
                      ),
                    ),
                  )
                else if (_hasMore)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Center(
                      child: TextButton(
                        onPressed: _loadMore,
                        child: const Text('Load more songs'),
                      ),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

class _MadeForYouSkeleton extends StatefulWidget {
  const _MadeForYouSkeleton();

  @override
  State<_MadeForYouSkeleton> createState() => _MadeForYouSkeletonState();
}

class _MadeForYouSkeletonState extends State<_MadeForYouSkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 28),
      child: Column(
        children: <Widget>[
          const SectionHeader(
            title: 'Made for you',
            subtitle: 'Loading your music…',
            topPadding: 0,
          ),
          const SizedBox(height: 8),
          AnimatedBuilder(
            animation: _pulse,
            builder: (BuildContext context, Widget? child) {
              final double t = _pulse.value;
              return Opacity(
                opacity: 0.75 + t * 0.25,
                child: Transform.scale(scale: 0.94 + t * 0.06, child: child),
              );
            },
            child: ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: Image.asset(
                'assets/icon/app_icon.png',
                width: 64,
                height: 64,
                fit: BoxFit.cover,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
