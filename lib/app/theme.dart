import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'tokens.dart';
import '../core/utils/platform_ui.dart';

/// NexxPass application theme definitions using Material 3.
///
/// Component shapes and colours come from [AppRadius]/[AppShapes]/[AppColors]
/// so that every screen that relies on the theme looks identical. Screens
/// should not hand-roll `OutlineInputBorder`/`RoundedRectangleBorder`; if a
/// component needs a different tone, add a token here first.
class AppTheme {
  AppTheme._();

  static const String appTitle = 'NexxPass';

  // Seed color: deep obsidian black (#111114)
  static const Color _seedColor = Color(0xFF111114);

  static ThemeData get lightTheme => build(brightness: Brightness.light);
  static ThemeData get darkTheme => build(brightness: Brightness.dark);

  static ThemeData build({required Brightness brightness, Color? accentColor}) {
    final isDark = brightness == Brightness.dark;
    final isMacOS = isMacOSUi;

    // The brand (black / white) is the accent unless the user picked one.
    final effectiveAccent = accentColor ?? _seedColor;
    final isMonochrome =
        effectiveAccent.toARGB32() == const Color(0xFF111114).toARGB32();

    final baseScheme = ColorScheme.fromSeed(
      seedColor: effectiveAccent,
      brightness: brightness,
    );
    // 60-30-10: surfaces and ink are always the neutral NexxPass palette,
    // whatever the accent; only the accent (the 10%) changes.
    final neutralScheme = baseScheme.copyWith(
      surface: AppPalette.surface(isDark),
      onSurface: AppPalette.ink(isDark),
      onSurfaceVariant: AppPalette.inkMuted(isDark),
      surfaceContainerLowest: isDark
          ? AppPalette.canvasDark
          : AppPalette.surfaceLight,
      surfaceContainerLow: AppPalette.surface(isDark),
      surfaceContainer: isDark ? AppPalette.raisedDark : AppPalette.canvasLight,
      surfaceContainerHigh: isDark
          ? const Color(0xFF2C2C31)
          : const Color(0xFFEDEDF0),
      surfaceContainerHighest: isDark
          ? const Color(0xFF36363B)
          : const Color(0xFFE5E5EA),
      surfaceTint: Colors.transparent,
      outline: isDark
          ? Colors.white.withValues(alpha: 0.24)
          : AppPalette.inkLight.withValues(alpha: 0.24),
      outlineVariant: AppPalette.border(isDark),
      secondary: AppPalette.ink(isDark),
      onSecondary: AppPalette.onAccent(isDark),
      secondaryContainer: AppPalette.subtle(isDark),
      onSecondaryContainer: AppPalette.ink(isDark),
      tertiary: AppPalette.ink(isDark),
      onTertiary: AppPalette.onAccent(isDark),
      tertiaryContainer: AppPalette.subtle(isDark),
      onTertiaryContainer: AppPalette.ink(isDark),
      error: AppPalette.red(isDark),
      // White on the dark-mode red (#F87171) is under 3:1; ink reads.
      onError: isDark ? AppPalette.inkLight : Colors.white,
      inverseSurface: AppPalette.ink(isDark),
      onInverseSurface: AppPalette.onAccent(isDark),
    );
    final scheme = isMonochrome
        ? neutralScheme.copyWith(
            primary: AppPalette.accent(isDark),
            onPrimary: AppPalette.onAccent(isDark),
            primaryContainer: AppPalette.subtle(isDark),
            onPrimaryContainer: AppPalette.ink(isDark),
          )
        : neutralScheme.copyWith(
            primary: effectiveAccent,
            onPrimary: effectiveAccent.computeLuminance() > 0.55
                ? const Color(0xFF111114)
                : Colors.white,
            primaryContainer: effectiveAccent.withValues(
              alpha: isDark ? 0.25 : 0.15,
            ),
            onPrimaryContainer: isDark ? Colors.white : effectiveAccent,
          );

    return ThemeData(
      useMaterial3: true,
      platform: isMacOS ? TargetPlatform.macOS : null,
      cupertinoOverrideTheme: CupertinoThemeData(
        brightness: isDark ? Brightness.dark : Brightness.light,
        primaryColor: scheme.primary,
        applyThemeToAll: true,
      ),
      fontFamily: isMacOS ? AppFonts.macOsSystemFont : null,
      fontFamilyFallback: isMacOS ? AppFonts.macOsSystemFontFallback : null,
      typography: isMacOS
          ? Typography.material2021(platform: TargetPlatform.macOS)
          : null,
      textTheme: isMacOS
          ? (isDark
                    ? Typography.material2021(platform: TargetPlatform.macOS)
                          .white
                    : Typography.material2021(platform: TargetPlatform.macOS)
                          .black)
                .apply(
                  fontFamily: AppFonts.macOsSystemFont,
                  fontFamilyFallback: AppFonts.macOsSystemFontFallback,
                )
          : null,
      colorScheme: scheme,
      scaffoldBackgroundColor: AppPalette.canvas(isDark),

      appBarTheme: AppBarTheme(
        centerTitle: true,
        elevation: 0,
        backgroundColor: Colors.transparent,
        foregroundColor: scheme.onSurface,
        surfaceTintColor: Colors.transparent,
        systemOverlayStyle: SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
          statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
          systemNavigationBarColor: Colors.transparent,
          systemNavigationBarIconBrightness: isDark
              ? Brightness.light
              : Brightness.dark,
        ),
        iconTheme: IconThemeData(color: scheme.onSurface, size: 24),
        actionsIconTheme: IconThemeData(color: scheme.onSurface, size: 24),
      ),

      dialogTheme: DialogThemeData(
        backgroundColor: isDark
            ? AppPalette.surfaceDark.withValues(alpha: 0.96)
            : Colors.white.withValues(alpha: 0.96),
        barrierColor: Colors.black.withValues(alpha: isDark ? 0.42 : 0.20),
        elevation: isDark ? 0 : 14,
        shadowColor: Colors.black.withValues(alpha: isDark ? 0.50 : 0.16),
        surfaceTintColor: Colors.transparent,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.lg),
          side: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.14)
                : Colors.black.withValues(alpha: 0.08),
            width: 1.0,
          ),
        ),
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        actionsPadding: const EdgeInsets.fromLTRB(22, 4, 22, 20),
        constraints: const BoxConstraints(maxWidth: 440),
        titleTextStyle: TextStyle(
          fontWeight: FontWeight.w700,
          fontSize: 18,
          letterSpacing: -0.25,
          color: scheme.onSurface,
        ),
      ),

      // Cards: the default content surface — `md` (12).
      cardTheme: CardThemeData(
        elevation: isDark ? 0 : 1,
        color: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        shape: isMacOS
            ? RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadius.md),
              )
            : AppShapes.card,
        clipBehavior: Clip.antiAlias,
      ),

      // Inputs are controls: the control radius (`sm`, 8) on every platform,
      // like buttons, search fields and switches.
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isMacOS
            ? (isDark
                  ? Colors.white.withValues(alpha: 0.06)
                  : Colors.black.withValues(alpha: 0.04))
            : null,
        contentPadding: isMacOS
            ? const EdgeInsets.symmetric(horizontal: 14, vertical: 13)
            : const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
        border: isMacOS
            ? OutlineInputBorder(borderRadius: AppRadius.radiusSm)
            : AppShapes.input,
        enabledBorder: isMacOS
            ? OutlineInputBorder(
                borderRadius: AppRadius.radiusSm,
                borderSide: BorderSide(
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.12)
                      : Colors.black.withValues(alpha: 0.10),
                ),
              )
            : OutlineInputBorder(
                borderRadius: AppRadius.radiusSm,
                borderSide: BorderSide(
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.16)
                      : Colors.black.withValues(alpha: 0.14),
                ),
              ),
        focusedBorder: OutlineInputBorder(
          borderRadius: AppRadius.radiusSm,
          borderSide: BorderSide(color: scheme.primary, width: 1.8),
        ),
        errorBorder: isMacOS
            ? OutlineInputBorder(
                borderRadius: AppRadius.radiusSm,
                borderSide: BorderSide(color: scheme.error),
              )
            : AppShapes.inputError(scheme),
        focusedErrorBorder: isMacOS
            ? OutlineInputBorder(
                borderRadius: AppRadius.radiusSm,
                borderSide: BorderSide(color: scheme.error, width: 1.8),
              )
            : AppShapes.inputErrorFocused(scheme),
        disabledBorder: isMacOS
            ? OutlineInputBorder(
                borderRadius: AppRadius.radiusSm,
                borderSide: BorderSide(
                  color: scheme.onSurface.withValues(alpha: 0.10),
                ),
              )
            : AppShapes.inputDisabled(scheme),
      ),

      // Buttons: the control radius (`sm`) everywhere.
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: isMacOS
              ? const RoundedRectangleBorder(borderRadius: AppRadius.radiusSm)
              : AppShapes.button,
          backgroundColor: scheme.primary,
          foregroundColor: scheme.onPrimary,
          padding: isMacOS
              ? const EdgeInsets.symmetric(horizontal: 18, vertical: 11)
              : null,
          elevation: isMacOS ? 0 : null,
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          shape: isMacOS
              ? const RoundedRectangleBorder(borderRadius: AppRadius.radiusSm)
              : AppShapes.button,
          backgroundColor: scheme.primary,
          foregroundColor: scheme.onPrimary,
          padding: isMacOS
              ? const EdgeInsets.symmetric(horizontal: 18, vertical: 11)
              : null,
          elevation: isMacOS ? 0 : null,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          shape: isMacOS
              ? const RoundedRectangleBorder(borderRadius: AppRadius.radiusSm)
              : AppShapes.button,
          foregroundColor: scheme.primary,
          padding: isMacOS
              ? const EdgeInsets.symmetric(horizontal: 18, vertical: 11)
              : null,
          side: BorderSide(
            color: isMonochrome
                ? (isDark
                      ? Colors.white.withValues(alpha: 0.35)
                      : const Color(0xFF111114).withValues(alpha: 0.25))
                : scheme.primary.withValues(alpha: isDark ? 0.40 : 0.28),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          shape: isMacOS
              ? const RoundedRectangleBorder(borderRadius: AppRadius.radiusSm)
              : AppShapes.button,
          foregroundColor: scheme.primary,
          padding: isMacOS
              ? const EdgeInsets.symmetric(horizontal: 16, vertical: 10)
              : null,
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.radiusSm),
        backgroundColor: scheme.primary,
        foregroundColor: scheme.onPrimary,
      ),

      // Text selection, controls & indicators
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: scheme.primary,
        selectionColor: scheme.primary.withValues(alpha: 0.28),
        selectionHandleColor: scheme.primary,
      ),
      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return scheme.primary;
          }
          return null;
        }),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ),
      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return scheme.primary;
          }
          return null;
        }),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return scheme.onPrimary;
          }
          return null;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return scheme.primary;
          }
          return null;
        }),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(color: scheme.primary),

      // Overlays: dialogs, menus and sheets use rounded Liquid Glass surfaces.
      popupMenuTheme: PopupMenuThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.radiusLg,
          side: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.14)
                : Colors.black.withValues(alpha: 0.08),
          ),
        ),
        color: isDark
            ? AppPalette.surfaceDark.withValues(alpha: 0.96)
            : Colors.white.withValues(alpha: 0.96),
        surfaceTintColor: Colors.transparent,
        elevation: isDark ? 8 : 10,
        shadowColor: Colors.black.withValues(alpha: isDark ? 0.45 : 0.16),
        menuPadding: const EdgeInsets.symmetric(vertical: 6),
      ),
      menuTheme: MenuThemeData(
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(
            isDark
                ? AppPalette.surfaceDark.withValues(alpha: 0.96)
                : Colors.white.withValues(alpha: 0.96),
          ),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          elevation: WidgetStatePropertyAll(isDark ? 8 : 10),
          shadowColor: WidgetStatePropertyAll(
            Colors.black.withValues(alpha: isDark ? 0.45 : 0.16),
          ),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(
              borderRadius: AppRadius.radiusLg,
              side: BorderSide(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.14)
                    : Colors.black.withValues(alpha: 0.08),
              ),
            ),
          ),
        ),
      ),
      dropdownMenuTheme: DropdownMenuThemeData(
        menuStyle: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(
            isDark
                ? AppPalette.surfaceDark.withValues(alpha: 0.96)
                : Colors.white.withValues(alpha: 0.96),
          ),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(
              borderRadius: AppRadius.radiusLg,
              side: BorderSide(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.14)
                    : Colors.black.withValues(alpha: 0.08),
              ),
            ),
          ),
        ),
      ),
      bottomNavigationBarTheme: const BottomNavigationBarThemeData(
        backgroundColor: Colors.transparent,
        elevation: 0,
      ),
      // Chips are small controls; tooltips are badges.
      chipTheme: const ChipThemeData(
        shape: RoundedRectangleBorder(borderRadius: AppRadius.radiusSm),
      ),
      // Material's tooltip text defaults to onInverseSurface, which is dark in
      // dark mode: on this dark badge it was black on black. Set both sides.
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: isDark ? const Color(0xF23A3A40) : const Color(0xE6111114),
          borderRadius: AppRadius.radiusXs,
          border: isDark
              ? Border.all(color: Colors.white.withValues(alpha: 0.14))
              : null,
        ),
        textStyle: const TextStyle(
          color: AppPalette.inkDark,
          fontSize: 12,
          fontWeight: FontWeight.w500,
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          shape: const WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: AppRadius.radiusSm),
          ),
          side: WidgetStatePropertyAll(
            BorderSide(color: scheme.outlineVariant),
          ),
        ),
      ),
      searchBarTheme: const SearchBarThemeData(
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: AppRadius.radiusSm),
        ),
      ),
      navigationBarTheme: const NavigationBarThemeData(
        indicatorShape: RoundedRectangleBorder(
          borderRadius: AppRadius.radiusSm,
        ),
        backgroundColor: Colors.transparent,
        elevation: 0,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        shape: AppShapes.sheet,
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        constraints: const BoxConstraints(maxWidth: 520),
      ),
      snackBarTheme: const SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: AppShapes.snackbar,
        backgroundColor: AppPalette.inkLight,
        contentTextStyle: TextStyle(color: AppPalette.surfaceLight),
      ),

      // List tiles and chips inherit the surface they sit on; give selected
      // states the same `md` rounding as the card behind them.
      listTileTheme: ListTileThemeData(
        shape: isMacOS
            ? RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadius.sm),
              )
            : AppShapes.card,
        selectedColor: scheme.primary,
        selectedTileColor: scheme.primary.withValues(
          alpha: isDark ? 0.22 : 0.12,
        ),
      ),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant,
        thickness: 1,
        space: 1,
      ),

      // Fluid, zero-jank page transitions across all routes
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: NexxPassPageTransitionsBuilder(),
          TargetPlatform.iOS: NexxPassPageTransitionsBuilder(),
          TargetPlatform.macOS: NexxPassPageTransitionsBuilder(),
          TargetPlatform.linux: NexxPassPageTransitionsBuilder(),
          TargetPlatform.windows: NexxPassPageTransitionsBuilder(),
        },
      ),
    );
  }
}

/// Butter-smooth, memory-efficient page transition builder.
///
/// Combines a subtle horizontal glide (3%) and fade-in with easeOutCubic curve,
/// while the outgoing route gently recedes and dims. Uses only composited
/// GPU transforms without extra layout passes, keeping frame times < 3ms
/// and RAM usage constant.
class NexxPassPageTransitionsBuilder extends PageTransitionsBuilder {
  const NexxPassPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final enterCurve = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    final exitCurve = CurvedAnimation(
      parent: secondaryAnimation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );

    return SlideTransition(
      position: Tween<Offset>(
        begin: const Offset(0.03, 0.0),
        end: Offset.zero,
      ).animate(enterCurve),
      child: FadeTransition(
        opacity: Tween<double>(begin: 0.0, end: 1.0).animate(enterCurve),
        child: SlideTransition(
          position: Tween<Offset>(
            begin: Offset.zero,
            end: const Offset(-0.015, 0.0),
          ).animate(exitCurve),
          child: FadeTransition(
            opacity: Tween<double>(begin: 1.0, end: 0.90).animate(exitCurve),
            child: child,
          ),
        ),
      ),
    );
  }
}
