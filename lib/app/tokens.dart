import 'package:material_ui/material_ui.dart';

/// Central design tokens for NexxPass.
///
/// Every radius, shape and accent colour in the app resolves to a value in
/// this file so that visually equivalent components stay equivalent. The
/// scale is deliberately small — six radii cover the whole app:
///
/// | token  | value | used for                                          |
/// |--------|-------|---------------------------------------------------|
/// | `xs`   | 6     | micro badges / inline pills                       |
/// | `sm`   | 8     | small surfaces: toasts, error boxes, inline panels|
/// | `md`   | 12    | **default surface**: cards, inputs, banners       |
/// | `lg`   | 16    | overlay surfaces: dialogs, menus, hero cards      |
/// | `xl`   | 20    | bottom sheets (top corners)                       |
/// | `pill` | 999   | buttons, search bar, dock, chips                  |
///
/// Differentiation rule: **actions are pills, content is `md`, overlays are
/// `lg`/`xl`.**
abstract final class AppRadius {
  /// Micro badge / inline pill (6).
  static const double xs = 6;

  /// Small surface — toast, error box, inline panel (8).
  static const double sm = 8;

  /// Default content surface — card, input field, banner (12).
  static const double md = 12;

  /// Overlay surface — dialog, menu, hero card (16).
  static const double lg = 16;

  /// Sheet surface (20).
  static const double xl = 20;

  /// Fully rounded — buttons, search bar, dock, chips.
  static const double pill = 999;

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
  /// Card / banner / content container (matches dashboard & dock roundness).
  static const ShapeBorder card = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(22)),
  );

  /// Input field outline. Also the theme-wide `InputDecoration` border.
  static const InputBorder input = OutlineInputBorder(
    borderRadius: AppRadius.radiusXl,
  );

  /// Input field outline focused (2px primary).
  static InputBorder inputFocused(ColorScheme scheme) => OutlineInputBorder(
    borderRadius: AppRadius.radiusXl,
    borderSide: BorderSide(color: scheme.primary, width: 2),
  );

  /// Input field outline in error (1px error).
  static InputBorder inputError(ColorScheme scheme) => OutlineInputBorder(
    borderRadius: AppRadius.radiusXl,
    borderSide: BorderSide(color: scheme.error),
  );

  /// Input field outline in error, focused (2px error).
  static InputBorder inputErrorFocused(ColorScheme scheme) =>
      OutlineInputBorder(
        borderRadius: AppRadius.radiusXl,
        borderSide: BorderSide(color: scheme.error, width: 2),
      );

  /// Input field outline while disabled.
  static InputBorder inputDisabled(ColorScheme scheme) => OutlineInputBorder(
    borderRadius: AppRadius.radiusXl,
    borderSide: BorderSide(color: scheme.onSurface.withValues(alpha: 0.12)),
  );

  /// Large-radius content surface (hero cards, feature panels).
  static const ShapeBorder large = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(24)),
  );

  /// Dialog / menu / popup overlay.
  static const ShapeBorder overlay = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(24)),
  );

  /// Modal bottom sheet (top corners only).
  static const ShapeBorder sheet = RoundedRectangleBorder(
    borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
  );

  /// SnackBar surface (pill-rounded).
  static const ShapeBorder snackbar = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(22)),
  );

  /// Search bar outline — the search field is a pill, not a text input.
  static const InputBorder search = OutlineInputBorder(
    borderRadius: AppRadius.pillAll,
  );

  /// Search bar outline focused (2px primary).
  static InputBorder searchFocused(ColorScheme scheme) => OutlineInputBorder(
    borderRadius: AppRadius.pillAll,
    borderSide: BorderSide(color: scheme.primary, width: 2),
  );

  /// Button surface — every button in the app is a pill.
  static const OutlinedBorder button = StadiumBorder();
}

/// Accent colours that fall outside Material's [ColorScheme] roles.
///
/// Status colours are mid-tones chosen to stay legible on both the light and
/// dark surfaces without per-brightness variants; destructive actions should
/// use `ColorScheme.error` instead of a literal.
abstract final class AppColors {
  // ── Status ────────────────────────────────────────────────────────────
  /// Positive outcome (import success, "copied", strong health score).
  static const Color success = Color(0xFF4CAF50);

  /// Positive outcome on a light surface where more contrast is needed.
  static const Color successStrong = Color(0xFF2E7D32);

  /// Caution (weak/needs-attention scores, expiring warnings).
  static const Color warning = Color(0xFFFFB300);

  /// Caution with more contrast (stale/expired warnings).
  static const Color warningStrong = Color(0xFFFF6F00);

  /// Attention / reuse problems (duplicate passwords).
  static const Color attention = Color(0xFFFF5722);

  /// Affordance highlight (favourite star, torch on).
  static const Color favorite = Color(0xFFFFC100);

  /// Mid tier on the health-score ramp.
  static const Color good = Color(0xFF26A69A);

  /// Track behind a progress indicator.
  static const Color track = Color(0xFFE0E0E0);

  /// Password-strength ramp, weakest → strongest. Shared by the vault
  /// creation meter and any future strength indicator.
  static const List<Color> strength = [
    Color(0xFFF44336), // red
    Color(0xFFFF9800), // orange
    Color(0xFFFDD835), // yellow shade700
    Color(0xFF8BC34A), // lightGreen
    Color(0xFF4CAF50), // green
  ];

  // ── Record-type accents ───────────────────────────────────────────────
  /// Colour for a record type; falls back to [ColorScheme] roles for the
  /// three types Material already tones (login, card, identity).
  static Color forRecordType(String type, ColorScheme scheme) => switch (type) {
    'login' => scheme.primary,
    'passkey' => passkey,
    'card' => scheme.secondary,
    'identity' => scheme.tertiary,
    'authenticator' => authenticator,
    'secure_note' => secureNote,
    'ssh_key' => sshKey,
    'wifi' => wifi,
    'database' => database,
    'api_credential' => api,
    _ => scheme.primary,
  };

  /// Record-type accents not covered by the Material scheme.
  static const Color authenticator = Color(0xFFFF8F00);
  static const Color secureNote = Color(0xFFFF9800);
  static const Color sshKey = Color(0xFF607D8B);
  static const Color wifi = Color(0xFF009688);
  static const Color database = Color(0xFF3F51B5);
  static const Color api = Color(0xFF0D9488);
  static const Color passkey = Color(0xFF00ACC1);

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

  /// Signature accent purple (#B46EFA) solely reserved for the dock '+' icon.
  static const Color accentPurple = Color(0xFFB46EFA);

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
  }) =>
      TextStyle(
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
