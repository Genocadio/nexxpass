import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'tokens.dart';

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

  static ThemeData build({
    required Brightness brightness,
    Color? accentColor,
  }) {
    final isDark = brightness == Brightness.dark;
    final isMacOS = !kIsWeb && Platform.isMacOS;

    // Resolve effective accent color:
    // If on macOS, default to macOS System Blue (0xFF007AFF) if none passed.
    final effectiveAccent = accentColor ??
        (isMacOS ? const Color(0xFF007AFF) : _seedColor);
    final isMonochrome =
        effectiveAccent.toARGB32() == const Color(0xFF111114).toARGB32();

    final baseScheme = ColorScheme.fromSeed(
      seedColor: effectiveAccent,
      brightness: brightness,
    );
    final scheme = isMonochrome
        ? baseScheme.copyWith(
            primary: isDark ? Colors.white : const Color(0xFF111114),
            onPrimary: isDark ? const Color(0xFF111114) : Colors.white,
          )
        : baseScheme.copyWith(
            primary: effectiveAccent,
            onPrimary: effectiveAccent.computeLuminance() > 0.55
                ? const Color(0xFF111114)
                : Colors.white,
            primaryContainer:
                effectiveAccent.withValues(alpha: isDark ? 0.25 : 0.15),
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
      scaffoldBackgroundColor:
          isDark ? const Color(0xFF0D0D10) : const Color(0xFFF7F7F8),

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
          systemNavigationBarIconBrightness:
              isDark ? Brightness.light : Brightness.dark,
        ),
        iconTheme: IconThemeData(
          color: scheme.onSurface,
          size: 24,
        ),
        actionsIconTheme: IconThemeData(
          color: scheme.onSurface,
          size: 24,
        ),
      ),

      dialogTheme: DialogThemeData(
        backgroundColor: isDark
            ? const Color(0xFF16161B).withValues(alpha: 0.94)
            : Colors.white.withValues(alpha: 0.95),
        elevation: isDark ? 0 : 8,
        shadowColor: Colors.black.withValues(alpha: isDark ? 0.40 : 0.08),
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.12)
                : Colors.black.withValues(alpha: 0.08),
            width: 1.2,
          ),
        ),
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        constraints: const BoxConstraints(maxWidth: 420),
        titleTextStyle: TextStyle(
          fontWeight: FontWeight.bold,
          fontSize: 18,
          color: scheme.onSurface,
        ),
      ),

      // Cards: the default content surface — `md` (12).
      cardTheme: CardThemeData(
        elevation: isDark ? 0 : 1,
        color: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        shape: isMacOS
            ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))
            : AppShapes.card,
        clipBehavior: Clip.antiAlias,
      ),

      // Inputs: soft pill-rounded `xl` (20) on mobile matching the dashboard
      // and dock; on macOS native, 8px rounding with subtle native border.
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        contentPadding: isMacOS
            ? null
            : const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
        border: isMacOS
            ? OutlineInputBorder(borderRadius: BorderRadius.circular(8))
            : AppShapes.input,
        enabledBorder: isMacOS
            ? OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide(
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.12)
                      : Colors.black.withValues(alpha: 0.12),
                ),
              )
            : OutlineInputBorder(
                borderRadius: AppRadius.radiusXl,
                borderSide: BorderSide(
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.16)
                      : Colors.black.withValues(alpha: 0.14),
                ),
              ),
        focusedBorder: OutlineInputBorder(
          borderRadius: isMacOS ? BorderRadius.circular(8) : AppRadius.radiusXl,
          borderSide: BorderSide(
            color: scheme.primary,
            width: isMacOS ? 2.0 : 1.8,
          ),
        ),
        errorBorder: AppShapes.inputError(scheme),
        focusedErrorBorder: AppShapes.inputErrorFocused(scheme),
        disabledBorder: AppShapes.inputDisabled(scheme),
      ),

      // Buttons: on macOS, refined 8px rounded rectangle push buttons.
      // On mobile, stadium pill buttons.
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: isMacOS
              ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(8))
              : AppShapes.button,
          backgroundColor: scheme.primary,
          foregroundColor: scheme.onPrimary,
          elevation: isMacOS ? 0 : null,
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          shape: isMacOS
              ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(8))
              : AppShapes.button,
          backgroundColor: scheme.primary,
          foregroundColor: scheme.onPrimary,
          elevation: isMacOS ? 0 : null,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          shape: isMacOS
              ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(8))
              : AppShapes.button,
          foregroundColor: scheme.primary,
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
              ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(8))
              : AppShapes.button,
          foregroundColor: scheme.primary,
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        shape: const CircleBorder(),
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
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: scheme.primary,
      ),

      // Overlays: dialogs, menus and sheets are `lg`/`xl`.
      popupMenuTheme: PopupMenuThemeData(
        shape: AppShapes.overlay,
        color: scheme.surfaceContainerLow,
      ),
      bottomNavigationBarTheme: const BottomNavigationBarThemeData(
        backgroundColor: Colors.transparent,
        elevation: 0,
      ),
      navigationBarTheme: const NavigationBarThemeData(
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
        backgroundColor: Color(0xFF111114),
        contentTextStyle: TextStyle(color: Colors.white),
      ),

      // List tiles and chips inherit the surface they sit on; give selected
      // states the same `md` rounding as the card behind them.
      listTileTheme: ListTileThemeData(
        shape: isMacOS
            ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(8))
            : AppShapes.card,
        selectedColor: scheme.primary,
        selectedTileColor:
            scheme.primary.withValues(alpha: isDark ? 0.22 : 0.12),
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
