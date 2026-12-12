import 'package:flutter/widgets.dart';

/// Bottom clearance for scrollable content under the floating shell chrome.
///
/// AppShell uses `extendBody: true` (glass nav + mini-player + optional banner),
/// so body content must pad itself — otherwise the last rows are untappable
/// under the system nav / ads / glass bar.
class ShellBottomInset {
  ShellBottomInset._();

  /// banner(~50) + mini(~64) + glass pill(~72) + gaps/margins.
  static const double floatingChrome = 200;

  /// Extra pad for modal sheets above system navigation only.
  static double systemOnly(BuildContext context) {
    return MediaQuery.viewPaddingOf(context).bottom + 16;
  }

  /// Full pad for Home / Library / Radio / Profile scroll views.
  static double scrollPadding(BuildContext context) {
    return floatingChrome + MediaQuery.viewPaddingOf(context).bottom;
  }

  static Widget spacer(BuildContext context) {
    return SizedBox(height: scrollPadding(context));
  }

  static Widget systemSpacer(BuildContext context) {
    return SizedBox(height: systemOnly(context));
  }
}
