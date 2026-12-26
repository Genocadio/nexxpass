import 'package:material_ui/material_ui.dart';

/// Central design tokens for NexxPass.
///
/// Every radius, shape and accent colour in the app resolves to a value in
/// this file so that visually equivalent components stay equivalent.
///
/// Corners follow the macOS window: its corner is 16 and the panes sit 6 in
/// from the edge, so a pane's corner is 16 - 6 = 10 and curves around the same
/// centre as the window's (concentric). Everything else steps off that:
///
/// | token | value | used for                                             |
/// |-------|-------|------------------------------------------------------|
/// | `xs`  | 6     | badges, tags, tiny chips                             |
/// | `sm`  | 8     | controls: buttons, inputs, search, copy buttons, rows|
/// | `md`  | 10    | surfaces: panes, cards, banners, toasts              |
/// | `lg`  | 12    | overlays: dialogs, menus, popovers, sheets           |
/// | `pill`| 999   | only dots, progress bars and avatars                 |
///
/// A control inside a surface is one step smaller than the surface, so the
/// two read as nested rather than as clashing curves.
abstract final class AppRadius {
  /// The main window's corner as AppKit draws it (`NSWindow._cornerRadius`
  /// for a titled, unified-toolbar window).
  static const double windowCorner = 16;

  /// Gap between the window edge and the panes, and between panes.
  static const double windowInset = 6;

  /// A control inside a control, such as a button inside a text field (4):
  /// the field's corner minus its inset, kept at 4 so it never turns sharp.
  static const double nested = 4;

  /// Badge / tag / tiny chip (6).
  static const double xs = 6;

  /// Control — button, input, search field, copy button, list row (8).
  static const double sm = 8;

  /// Surface — pane, card, banner, toast; concentric with the window (10).
  static const double md = windowCorner - windowInset;

  /// Overlay — dialog, menu, popover, sheet (12).
  static const double lg = 12;

  /// Sheets use the overlay radius.
  static const double xl = lg;

  /// Fully round — dots, progress bars, avatars only.
  static const double pill = 999;

  static const BorderRadius radiusNested = BorderRadius.all(
    Radius.circular(nested),
  );
  static const BorderRadius radiusXs = BorderRadius.all(Radius.circular(xs));
  static const BorderRadius radiusSm = BorderRadius.all(Radius.circular(sm));
  static const BorderRadius radiusMd = BorderRadius.all(Radius.circular(md));
  static const BorderRadius radiusLg = BorderRadius.all(Radius.circular(lg));
  static const BorderRadius radiusXl = BorderRadius.all(Radius.circular(xl));
  static const BorderRadius pillAll = BorderRadius.all(Radius.circular(pill));

  /// Top corners only, for modal bottom sheets.
  static const BorderRadius sheetTop = BorderRadius.vertical(
    top: Radius.circular(xl),
  );
}

/// Canonical [ShapeBorder]s built from [AppRadius].
///
/// Use these instead of hand-rolling `RoundedRectangleBorder` so a radius
/// change is a one-line edit.
abstract final class AppShapes {
  /// Card / banner / content container.
  static const ShapeBorder card = RoundedRectangleBorder(
    borderRadius: AppRadius.radiusMd,
  );

  /// Input field outline. Also the theme-wide `InputDecoration` border.
  static const InputBorder input = OutlineInputBorder(
    borderRadius: AppRadius.radiusSm,
  );

  /// Input field outline focused (2px primary).
  static InputBorder inputFocused(ColorScheme scheme) => OutlineInputBorder(
    borderRadius: AppRadius.radiusSm,
    borderSide: BorderSide(color: scheme.primary, width: 2),
  );

  /// Input field outline in error (1px error).
  static InputBorder inputError(ColorScheme scheme) => OutlineInputBorder(
    borderRadius: AppRadius.radiusSm,
    borderSide: BorderSide(color: scheme.error),
  );

  /// Input field outline in error, focused (2px error).
  static InputBorder inputErrorFocused(ColorScheme scheme) =>
      OutlineInputBorder(
        borderRadius: AppRadius.radiusSm,
        borderSide: BorderSide(color: scheme.error, width: 2),
      );

  /// Input field outline while disabled.
  static InputBorder inputDisabled(ColorScheme scheme) => OutlineInputBorder(
    borderRadius: AppRadius.radiusSm,
    borderSide: BorderSide(color: scheme.onSurface.withValues(alpha: 0.12)),
  );

  /// Hero cards and feature panels: a surface.
  static const ShapeBorder large = RoundedRectangleBorder(
    borderRadius: AppRadius.radiusMd,
  );

  /// Dialog / menu / popup overlay.
  static const ShapeBorder overlay = RoundedRectangleBorder(
    borderRadius: AppRadius.radiusLg,
  );

  /// Modal bottom sheet (top corners only).
  static const ShapeBorder sheet = RoundedRectangleBorder(
    borderRadius: AppRadius.sheetTop,
  );

  /// SnackBar surface.
  static const ShapeBorder snackbar = RoundedRectangleBorder(
    borderRadius: AppRadius.radiusMd,
  );

  /// Search field outline: a control.
  static const InputBorder search = OutlineInputBorder(
    borderRadius: AppRadius.radiusSm,
  );

  /// Search bar outline focused (2px primary).
  static InputBorder searchFocused(ColorScheme scheme) => OutlineInputBorder(
    borderRadius: AppRadius.radiusSm,
    borderSide: BorderSide(color: scheme.primary, width: 2),
  );

  /// Button surface: a control.
  static const OutlinedBorder button = RoundedRectangleBorder(
    borderRadius: AppRadius.radiusSm,
  );
}

/// The NexxPass palette: the same values as the browser extension
/// (browser_extension/src/popup/popup.css, options.css and the in-page UI;
/// test/app_palette_test.dart keeps them in step).
///
/// 60-30-10:
///  * 60% neutral canvas and surfaces,
///  * 30% ink, cards and borders,
///  * 10% the brand: black in light mode, white in dark (like the icon),
///    for primary buttons, selection and focus.
/// Red, amber and green only mark state (errors, warnings, strength).
abstract final class AppPalette {
  // 60 — canvas and surfaces
  static const Color canvasLight = Color(0xFFF5F5F7);
  static const Color canvasDark = Color(0xFF141416);
  static const Color surfaceLight = Color(0xFFFFFFFF);
  static const Color surfaceDark = Color(0xFF1C1C1F);
  static const Color raisedLight = Color(0xFFFAFAFB);
  static const Color raisedDark = Color(0xFF242428);

  // 30 — ink
  static const Color inkLight = Color(0xFF111114);
  static const Color inkDark = Color(0xFFF5F5F7);

  // 10 — brand accent (the ink colour) and the colour on top of it
  static const Color accentHoverLight = Color(0xFF2C2C31);
  static const Color accentHoverDark = Color(0xFFFFFFFF);

  // State only
  static const Color greenLight = Color(0xFF16A34A);
  static const Color greenDark = Color(0xFF22C55E);
  static const Color amberLight = Color(0xFFD97706);
  static const Color amberDark = Color(0xFFF59E0B);
  static const Color redLight = Color(0xFFDC2626);
  static const Color redDark = Color(0xFFF87171);

  static Color canvas(bool isDark) => isDark ? canvasDark : canvasLight;
  static Color surface(bool isDark) => isDark ? surfaceDark : surfaceLight;
  static Color raised(bool isDark) => isDark ? raisedDark : raisedLight;
  static Color ink(bool isDark) => isDark ? inkDark : inkLight;
  static Color inkMuted(bool isDark) => isDark
      ? inkDark.withValues(alpha: 0.6)
      : inkLight.withValues(alpha: 0.64);
  static Color border(bool isDark) => isDark
      ? Colors.white.withValues(alpha: 0.1)
      : inkLight.withValues(alpha: 0.1);
  static Color subtle(bool isDark) => isDark
      ? Colors.white.withValues(alpha: 0.06)
      : inkLight.withValues(alpha: 0.05);
  static Color accent(bool isDark) => ink(isDark);
  static Color onAccent(bool isDark) => isDark ? inkLight : surfaceLight;

  /// Text/icon colour that reads on [background]: ink on light, white on dark.
  static Color on(Color background) =>
      background.computeLuminance() > 0.5 ? inkLight : surfaceLight;

  static Color green(bool isDark) => isDark ? greenDark : greenLight;
  static Color amber(bool isDark) => isDark ? amberDark : amberLight;
  static Color red(bool isDark) => isDark ? redDark : redLight;
}

/// Accent colours that fall outside Material's [ColorScheme] roles.
///
/// Status colours are mid-tones chosen to stay legible on both the light and
/// dark surfaces without per-brightness variants; destructive actions should
/// use `ColorScheme.error` instead of a literal.
abstract final class AppColors {
  // ── Status (from [AppPalette]; light-mode tones, legible on both) ──────
  /// Positive outcome (import success, "copied", strong health score).
  static const Color success = AppPalette.greenLight;

  /// Positive outcome where more contrast is needed.
  static const Color successStrong = Color(0xFF15803D);

  /// Caution (weak/needs-attention scores, expiring warnings).
  static const Color warning = AppPalette.amberDark;

  /// Caution with more contrast (stale/expired warnings).
  static const Color warningStrong = AppPalette.amberLight;

  /// Attention / reuse problems (duplicate passwords).
  static const Color attention = AppPalette.redLight;

  /// Affordance highlight (favourite star, torch on).
  static const Color favorite = AppPalette.amberDark;

  /// Mid tier on the health-score ramp.
  static const Color good = AppPalette.greenLight;

  /// Track behind a progress indicator.
  static const Color track = Color(0xFFE5E5EA);

  /// [state] adjusted until it reads as text (4.5:1) on this mode's
  /// surfaces and on a light tint of itself: darkened in light mode,
  /// lightened in dark mode. Bars and fills keep the plain state colour;
  /// words and icons drawn in it use this.
  static Color stateText(Color state, {required bool isDark}) {
    final surface = isDark ? AppPalette.raisedDark : AppPalette.surfaceLight;
    final toward = isDark ? Colors.white : Colors.black;
    var c = state.withValues(alpha: 1);
    for (var t = 0.0; t <= 1.0; t += 0.05) {
      c = Color.lerp(state.withValues(alpha: 1), toward, t)!;
      // 5.5 against the surface keeps 4.5 on a light tint of the state.
      if (_contrast(c, surface) >= 5.5) break;
    }
    return c;
  }

  static double _contrast(Color a, Color b) {
    final la = a.computeLuminance(), lb = b.computeLuminance();
    final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
    return (hi + 0.05) / (lo + 0.05);
  }

  /// Password-strength ramp, weakest → strongest (state colours only).
  static const List<Color> strength = [
    AppPalette.redLight,
    Color(0xFFEA580C),
    AppPalette.amberLight,
    Color(0xFF65A30D),
    AppPalette.greenLight,
  ];

  // ── Record types ──────────────────────────────────────────────────────
  /// Record types are told apart by icon, not colour: avatars stay neutral
  /// (the 30%) so the brand colour is kept for what you act on.
  static Color forRecordType(String type, ColorScheme scheme) =>
      scheme.onSurface;

  /// Record-type marks used outside a [ColorScheme] (e.g. the passkey
  /// badge): one neutral grey that reads on light and dark surfaces.
  static const Color recordNeutral = Color(0xFF8E8E93);
  static const Color authenticator = recordNeutral;
  static const Color secureNote = recordNeutral;
  static const Color sshKey = recordNeutral;
  static const Color wifi = recordNeutral;
  static const Color database = recordNeutral;
  static const Color api = recordNeutral;
  static const Color passkey = recordNeutral;

  /// Main app color: deep obsidian black (#111114) used across buttons and UI.
  static const Color mainBlack = Color(0xFF111114);

  /// macOS system accent color standards.
  static const Color macOsBlue = Color(0xFF007AFF);
  static const Color macOsPurple = Color(0xFFAF52DE);
  static const Color macOsPink = Color(0xFFFF2D55);
  static const Color macOsRed = Color(0xFFFF3B30);
  static const Color macOsOrange = Color(0xFFFF9500);
  static const Color macOsYellow = Color(0xFFFFCC00);
  static const Color macOsGreen = Color(0xFF34C759);
  static const Color macOsGraphite = Color(0xFF8E8E93);

  /// Primary modern monochrome accents.
  static const Color accentBlack = Color(0xFF111114);
  static const Color accentWhite = Color(0xFFFFFFFF);
}

/// Typography and font definitions for macOS and cross-platform native feel.
abstract final class AppFonts {
  /// macOS native San Francisco system font.
  static const String macOsSystemFont = '.AppleSystemUIFont';

  /// macOS native system font fallback cascade.
  static const List<String> macOsSystemFontFallback = [
    '.AppleSystemUIFont',
    'SF Pro Text',
    'SF Pro Display',
    'SF Pro',
    'Helvetica Neue',
    'Helvetica',
    'Arial',
  ];

  /// macOS native monospace font family (SF Mono).
  static const String macOsMono = 'SF Mono';

  /// Monospace fallback cascade prioritizing Apple's SF Mono and Menlo.
  static const List<String> monoFallback = [
    'SF Mono',
    'Menlo',
    'Monaco',
    'Courier New',
    'monospace',
  ];

  /// Canonical monospace style for TOTP codes, hashes, passwords, and IDs.
  static TextStyle mono({
    double? fontSize,
    FontWeight? fontWeight,
    Color? color,
    double? letterSpacing,
    double? height,
  }) => TextStyle(
    fontFamily: macOsMono,
    fontFamilyFallback: monoFallback,
    fontSize: fontSize,
    fontWeight: fontWeight,
    color: color,
    letterSpacing: letterSpacing,
    height: height,
  );
}

/// Shared text styles that are not part of [TextTheme] but appear on every
/// screen (field captions, secondary labels).
abstract final class AppText {
  /// Field caption / secondary label. Replaces the ad-hoc
  /// `TextStyle(color: Colors.grey)` scattered through the detail screens.
  static TextStyle caption(BuildContext context, {double size = 12}) =>
      TextStyle(
        fontSize: size,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        letterSpacing: -0.1,
      );
}
