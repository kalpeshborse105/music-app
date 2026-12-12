import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/storage/settings_store.dart';
import '../../state/library_controller.dart';
import '../screens/home_screen.dart';
import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';

/// JioSaavn-style music language picker.
/// Mandatory until the user confirms at least one language (default Hindi).
class LanguagePreferenceSheet extends StatefulWidget {
  final bool mandatory;

  const LanguagePreferenceSheet({super.key, this.mandatory = true});

  static Future<void> showIfNeeded(BuildContext context) async {
    final SettingsStore settings = context.read<SettingsStore>();
    if (settings.hasChosenMusicLanguages) return;

    // Returning user on a new install / device: reuse the languages saved in
    // their profile instead of asking again.
    final LibraryController library = context.read<LibraryController>();
    if (library.isAuthenticated) {
      try {
        await library
            .refreshProfile()
            .timeout(const Duration(seconds: 3));
      } catch (_) {}
      final String? saved = library.preferredLanguage;
      if (saved != null && saved.trim().isNotEmpty) {
        final List<String> langs = saved
            .split(',')
            .map((String s) => s.trim().toLowerCase())
            .where(SettingsStore.availableMusicLanguages.contains)
            .toList();
        if (langs.isNotEmpty) {
          settings.preferredLanguages = langs;
          unawaited(HomeScreen.applyLanguagePreferences());
          return;
        }
      }
    }
    if (!context.mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      backgroundColor: Colors.transparent,
      builder: (_) => const LanguagePreferenceSheet(mandatory: true),
    );
  }

  /// Settings / header — user can change anytime.
  static Future<void> showEditor(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const LanguagePreferenceSheet(mandatory: false),
    );
  }

  @override
  State<LanguagePreferenceSheet> createState() =>
      _LanguagePreferenceSheetState();
}

class _LanguagePreferenceSheetState extends State<LanguagePreferenceSheet> {
  static const Map<String, String> _native = <String, String>{
    'hindi': 'हिंदी',
    'english': 'English',
    'marathi': 'मराठी',
    'punjabi': 'ਪੰਜਾਬੀ',
    'tamil': 'தமிழ்',
    'telugu': 'తెలుగు',
    'gujarati': 'ગુજરાતી',
    'bengali': 'বাংলা',
    'kannada': 'ಕನ್ನಡ',
    'malayalam': 'മലയാളം',
    'bhojpuri': 'भोजपुरी',
    'haryanvi': 'हरियाणवी',
    'rajasthani': 'राजस्थानी',
    'odia': 'ଓଡ଼ିଆ',
    'assamese': 'অসমীয়া',
    'sanskrit': 'संस्कृत',
  };

  late Set<String> _selected;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final SettingsStore settings = context.read<SettingsStore>();
    _selected = settings.preferredLanguages.toSet();
    if (_selected.isEmpty) _selected = <String>{'hindi'};
  }

  String _english(String id) {
    if (id.isEmpty) return id;
    return id[0].toUpperCase() + id.substring(1);
  }

  Future<void> _save() async {
    if (_saving) return;
    if (_selected.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please select at least one language'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }
    setState(() => _saving = true);
    final SettingsStore settings = context.read<SettingsStore>();
    final LibraryController library = context.read<LibraryController>();
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    final NavigatorState navigator = Navigator.of(context);

    final List<String> before = settings.preferredLanguages.toList()..sort();
    final List<String> langs = _selected.toList()..sort();
    // Home already loaded the default (hindi) for a first launch, so only a
    // real change in the selection needs a reload.
    final bool changed = before.join(',') != langs.join(',');

    // Save locally first - this is what every API call reads.
    settings.preferredLanguages = langs;

    // Backend profile sync runs in the background (never blocks the UI).
    if (library.isAuthenticated) {
      unawaited(
        library
            .updateProfile(
              displayName: library.displayName.isNotEmpty
                  ? library.displayName
                  : (library.userEmail.split('@').first),
              preferredLanguage: langs.join(','),
            )
            .catchError((Object _) {}),
      );
    }

    // Close right away; Home repaints the new language instantly from cache /
    // local filter and fills the rest in the background (progress bar on top).
    if (mounted) navigator.pop();
    messenger.showSnackBar(
      const SnackBar(
        content: Text('Languages saved'),
        duration: Duration(seconds: 2),
      ),
    );
    if (changed) {
      unawaited(HomeScreen.applyLanguagePreferences());
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color surface =
        isDark ? const Color(0xFF1A1A1E) : Colors.white;

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.88,
      ),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
              child: Row(
                children: <Widget>[
                  if (!widget.mandatory)
                    IconButton(
                      icon: const Icon(Icons.arrow_back_rounded),
                      onPressed: () => Navigator.of(context).pop(),
                    )
                  else
                    const SizedBox(width: 48),
                  const Expanded(
                    child: Column(
                      children: <Widget>[
                        Text(
                          'What languages do you listen to?',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontFamily: 'Plus Jakarta Sans',
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        SizedBox(height: 2),
                        Text(
                          'Tap to select 1 or more',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontFamily: 'Inter',
                            fontSize: 12,
                            color: AppColors.outline,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 48),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: GridView.builder(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.sm,
                  AppSpacing.lg,
                  AppSpacing.md,
                ),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 10,
                  childAspectRatio: 2.35,
                ),
                itemCount: SettingsStore.availableMusicLanguages.length,
                itemBuilder: (BuildContext ctx, int i) {
                  final String id = SettingsStore.availableMusicLanguages[i];
                  final bool on = _selected.contains(id);
                  final Color accent = _accentFor(id);
                  return Material(
                    color: on
                        ? accent
                        : (isDark
                            ? AppColors.surfaceContainerHigh
                            : const Color(0xFFE8E8EC)),
                    borderRadius: BorderRadius.circular(14),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () {
                        setState(() {
                          if (on) {
                            if (_selected.length <= 1) return;
                            _selected.remove(id);
                          } else {
                            _selected.add(id);
                          }
                        });
                      },
                      child: Stack(
                        children: <Widget>[
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 10,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: <Widget>[
                                Text(
                                  _native[id] ?? _english(id),
                                  style: TextStyle(
                                    fontFamily: 'Plus Jakarta Sans',
                                    fontWeight: FontWeight.w700,
                                    fontSize: 16,
                                    color: on
                                        ? Colors.white
                                        : (isDark
                                            ? Colors.white
                                            : Colors.black87),
                                  ),
                                ),
                                Text(
                                  _english(id),
                                  style: TextStyle(
                                    fontFamily: 'Inter',
                                    fontSize: 12,
                                    fontStyle: FontStyle.italic,
                                    color: on
                                        ? Colors.white.withValues(alpha: 0.9)
                                        : AppColors.outline,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (on)
                            const Positioned(
                              top: 8,
                              right: 8,
                              child: CircleAvatar(
                                radius: 11,
                                backgroundColor: Color(0xFF00BFA5),
                                child: Icon(
                                  Icons.check_rounded,
                                  size: 14,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                0,
                AppSpacing.lg,
                AppSpacing.md,
              ),
              child: Column(
                children: <Widget>[
                  Text(
                    '${_selected.length} Selected',
                    style: const TextStyle(
                      fontFamily: 'Inter',
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF00BFA5),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: (_selected.isEmpty || _saving) ? null : _save,
                      child: _saving
                          ? const Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: <Widget>[
                                SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                    color: Colors.white,
                                  ),
                                ),
                                SizedBox(width: 10),
                                Text(
                                  'Saving…',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 16,
                                  ),
                                ),
                              ],
                            )
                          : const Text(
                              'Save',
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 16,
                              ),
                            ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Color _accentFor(String id) {
    const List<Color> palette = <Color>[
      Color(0xFFE85D04),
      Color(0xFFC9184A),
      Color(0xFF7B2CBF),
      Color(0xFF0077B6),
      Color(0xFF2D6A4F),
      Color(0xFF9B2226),
      Color(0xFFCA6702),
      Color(0xFF3A0CA3),
    ];
    return palette[id.hashCode.abs() % palette.length];
  }
}
