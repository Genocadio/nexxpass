import 'package:flutter/material.dart';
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

  static final ThemeData lightTheme = _build(Brightness.light);
  static final ThemeData darkTheme = _build(Brightness.dark);

  static ThemeData _build(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    final baseScheme = ColorScheme.fromSeed(
      seedColor: _seedColor,
      brightness: brightness,
    );
    final scheme = baseScheme.copyWith(
      primary: isDark ? Colors.white : const Color(0xFF111114),
      onPrimary: isDark ? const Color(0xFF111114) : Colors.white,
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: isDark ? const Color(0xFF0D0D10) : const Color(0xFFF7F7F8),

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
          systemNavigationBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
        ),
        iconTheme: IconThemeData(
          color: isDark ? Colors.white : const Color(0xFF111114),
          size: 24,
        ),
        actionsIconTheme: IconThemeData(
          color: isDark ? Colors.white : const Color(0xFF111114),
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
          color: isDark ? Colors.white : const Color(0xFF111114),
        ),
      ),

      // Cards: the default content surface — `md` (12).
      cardTheme: CardThemeData(
        elevation: isDark ? 0 : 1,
        color: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        shape: AppShapes.card,
        clipBehavior: Clip.antiAlias,
      ),

      // Inputs: every field in the app uses `md` (12), including dialogs —
      // no screen overrides this.
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        border: AppShapes.input,
        enabledBorder: AppShapes.input,
        focusedBorder: OutlineInputBorder(
          borderRadius: AppRadius.radiusMd,
          borderSide: BorderSide(
            color: isDark ? Colors.white : const Color(0xFF111114),
            width: 1.8,
          ),
        ),
        errorBorder: AppShapes.inputError(scheme),
        focusedErrorBorder: AppShapes.inputErrorFocused(scheme),
        disabledBorder: AppShapes.inputDisabled(scheme),
      ),

      // Buttons: actions are always pills, main color #111114 (light) / white (dark).
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: AppShapes.button,
          backgroundColor: isDark ? Colors.white : const Color(0xFF111114),
          foregroundColor: isDark ? const Color(0xFF111114) : Colors.white,
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          shape: AppShapes.button,
          backgroundColor: isDark ? Colors.white : const Color(0xFF111114),
          foregroundColor: isDark ? const Color(0xFF111114) : Colors.white,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          shape: AppShapes.button,
          foregroundColor: isDark ? Colors.white : const Color(0xFF111114),
          side: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.35)
                : const Color(0xFF111114).withValues(alpha: 0.25),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          shape: AppShapes.button,
          foregroundColor: isDark ? Colors.white : const Color(0xFF111114),
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        shape: const CircleBorder(),
        backgroundColor: isDark ? Colors.white : const Color(0xFF111114),
        foregroundColor: isDark ? const Color(0xFF111114) : Colors.white,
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
      listTileTheme: ListTileThemeData(shape: AppShapes.card),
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
