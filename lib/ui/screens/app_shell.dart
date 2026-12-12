import 'dart:ui';

import 'package:flutter/material.dart' hide SearchController;
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../data/services/admob_service.dart';
import '../../domain/playback/playback_controller.dart';
import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';
import '../widgets/ad_popup_dialog.dart';
import '../widgets/admob_banner_card.dart';
import '../widgets/language_preference_sheet.dart';
import '../widgets/mini_player.dart';
import 'home_screen.dart';
import 'library_screen.dart';
import 'profile_screen.dart';
import 'radio_screen.dart';

/// Root navigation shell with 4 destinations:
/// Home | Library | Radio | Profile
/// Responsive: Bottom Bar (mobile), Navigation Rail (desktop/tablet).
class AppShell extends StatefulWidget {
  const AppShell({super.key, this.initialIndex = 0});

  final int initialIndex;

  static void selectTab(BuildContext context, int index) {
    final _AppShellState? state = context.findAncestorStateOfType<_AppShellState>();
    state?._onDestinationSelected(index);
  }

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  late int _index = widget.initialIndex;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await LanguagePreferenceSheet.showIfNeeded(context);
      if (!mounted) return;
      // Do not force Home refresh here — Home already paints cache then SWR.
      await AdPopupDialog.showIfAvailable(context);
    });
  }

  static const List<Widget> _pages = <Widget>[
    HomeScreen(),
    LibraryScreen(),
    RadioScreen(),
    ProfileScreen(),
  ];

  void _onDestinationSelected(int i) {
    if (_index == i) {
      // Re-tap: reset viewport to start (scroll/shelves only — no data reload).
      if (i == 0) {
        HomeScreen.resetViewport();
      } else if (i == 1) {
        LibraryScreen.resetToDefault(context);
      }
      return;
    }

    final int prevIndex = _index;
    setState(() => _index = i);

    // Arriving on Home: always start from top / first shelf card.
    if (i == 0) {
      HomeScreen.resetViewport();
    } else if (prevIndex == 0) {
      HomeScreen.resetHorizontalShelves();
    }
    if (i == 1) {
      LibraryScreen.resetToDefault(context);
    }

    // Natural transitions: Library, Profile, or leaving Radio (radio-ending place).
    // Never while audio/radio is actively playing.
    if ((i == 1 || i == 3 || prevIndex == 2) && prevIndex != i) {
      final bool audioPlaying =
          context.read<PlaybackController>().isPlaying;
      AdMobService.instance.maybeShowInterstitialAtNaturalTransition(
        audioIsPlaying: audioPlaying,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final double screenWidth = MediaQuery.of(context).size.width;
    final bool isDesktop = screenWidth >= 800;

    if (isDesktop) {
      return Scaffold(
        body: Row(
          children: <Widget>[
            // Desktop Sidebar Navigation Rail
            NavigationRail(
              selectedIndex: _index,
              onDestinationSelected: _onDestinationSelected,
              backgroundColor: isDark ? AppColors.darkBg : AppColors.lightNavSurface,
              indicatorColor: isDark
                  ? AppColors.primary.withValues(alpha: 0.20)
                  : AppColors.lightPrimaryAccent.withValues(alpha: 0.14),
              labelType: NavigationRailLabelType.all,
              leading: Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Container(
                  width: 40,
                  height: 40,
                  decoration: const BoxDecoration(
                    gradient: AppColors.heroGradient,
                    borderRadius: BorderRadius.all(Radius.circular(12)),
                  ),
                  child: const Icon(Icons.graphic_eq_rounded, color: Colors.white, size: 24),
                ),
              ),
              destinations: <NavigationRailDestination>[
                NavigationRailDestination(
                  icon: const Icon(Icons.home_outlined),
                  selectedIcon: Icon(Icons.home_rounded, color: isDark ? AppColors.primaryLight : AppColors.lightSelectedNav),
                  label: const Text('Home'),
                ),
                NavigationRailDestination(
                  icon: const Icon(Icons.library_music_outlined),
                  selectedIcon: Icon(Icons.library_music_rounded, color: isDark ? AppColors.primaryLight : AppColors.lightSelectedNav),
                  label: const Text('Library'),
                ),
                NavigationRailDestination(
                  icon: const Icon(Icons.radio_outlined),
                  selectedIcon: Icon(Icons.radio_rounded, color: isDark ? AppColors.primaryLight : AppColors.lightSelectedNav),
                  label: const Text('Radio'),
                ),
                NavigationRailDestination(
                  icon: const Icon(Icons.person_outline_rounded),
                  selectedIcon: Icon(Icons.person_rounded, color: isDark ? AppColors.primaryLight : AppColors.lightSelectedNav),
                  label: const Text('Profile'),
                ),
              ],
            ),
            const VerticalDivider(thickness: 1, width: 1),
            // Main Content Area + Desktop MiniPlayer
            Expanded(
              child: Column(
                children: <Widget>[
                  Expanded(
                    child: IndexedStack(index: _index, children: _pages),
                  ),
                  // Pathshala-style sticky banner above player (Home + other tabs).
                  const AdMobBannerCard(
                    placement: AdBannerPlacement.shell,
                    margin: EdgeInsets.fromLTRB(
                      AppSpacing.md,
                      0,
                      AppSpacing.md,
                      4,
                    ),
                  ),
                  const MiniPlayer(),
                ],
              ),
            ),
          ],
        ),
      );
    }

    // Mobile Navigation Shell — Instagram-style floating glass pill nav.
    final Widget mobileScaffold = Scaffold(
      extendBody: true,
      body: IndexedStack(index: _index, children: _pages),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const AdMobBannerCard(
              placement: AdBannerPlacement.shell,
              margin: EdgeInsets.fromLTRB(
                AppSpacing.md,
                0,
                AppSpacing.md,
                4,
              ),
            ),
            const MiniPlayer(),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 4, 18, 10),
              child: _GlassPillNavBar(
                selectedIndex: _index,
                isDark: isDark,
                onSelected: _onDestinationSelected,
              ),
            ),
          ],
        ),
      ),
    );

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, dynamic result) async {
        if (didPop) return;
        if (_index != 0) {
          setState(() => _index = 0);
          return;
        }
        final bool? exitApp = await showDialog<bool>(
          context: context,
          builder: (BuildContext ctx) => AlertDialog(
            title: const Text('Exit Kalpkrut Beats?'),
            content: const Text('Are you sure you want to close the application?'),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: isDark ? AppColors.primary : AppColors.lightPrimaryAccent,
                ),
                onPressed: () => Navigator.of(ctx).pop(true),
                child: const Text('Exit'),
              ),
            ],
          ),
        );
        if (exitApp == true) {
          SystemNavigator.pop();
        }
      },
      child: mobileScaffold,
    );
  }
}

/// Floating frosted-glass pill bottom nav (Instagram-style).
class _GlassPillNavBar extends StatelessWidget {
  const _GlassPillNavBar({
    required this.selectedIndex,
    required this.isDark,
    required this.onSelected,
  });

  final int selectedIndex;
  final bool isDark;
  final ValueChanged<int> onSelected;

  static const List<({IconData icon, IconData selected, String label})> _items =
      <({IconData icon, IconData selected, String label})>[
    (icon: Icons.home_outlined, selected: Icons.home_rounded, label: 'Home'),
    (
      icon: Icons.library_music_outlined,
      selected: Icons.library_music_rounded,
      label: 'Library',
    ),
    (icon: Icons.radio_outlined, selected: Icons.radio_rounded, label: 'Radio'),
    (
      icon: Icons.person_outline_rounded,
      selected: Icons.person_rounded,
      label: 'Profile',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final Color glassFill = isDark
        ? Colors.white.withValues(alpha: 0.10)
        : Colors.white.withValues(alpha: 0.72);
    final Color glassBorder = isDark
        ? Colors.white.withValues(alpha: 0.18)
        : Colors.white.withValues(alpha: 0.85);
    final Color active = isDark ? Colors.white : Colors.black;
    final Color inactive = isDark
        ? Colors.white.withValues(alpha: 0.55)
        : Colors.black.withValues(alpha: 0.45);

    return ClipRRect(
      borderRadius: BorderRadius.circular(28),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: glassFill,
            borderRadius: BorderRadius.circular(28),
            border: Border.all(color: glassBorder, width: 1),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.12),
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: SizedBox(
            height: 58,
            child: Row(
              children: <Widget>[
                for (int i = 0; i < _items.length; i++)
                  Expanded(
                    child: InkWell(
                      onTap: () => onSelected(i),
                      customBorder: const CircleBorder(),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: <Widget>[
                          Icon(
                            selectedIndex == i
                                ? _items[i].selected
                                : _items[i].icon,
                            size: 24,
                            color: selectedIndex == i ? active : inactive,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _items[i].label,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: selectedIndex == i
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              color: selectedIndex == i ? active : inactive,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
