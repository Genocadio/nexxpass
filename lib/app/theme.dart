import 'package:flutter/material.dart';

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
      primary: isDark ? const Color(0xFFE2E2E5) : const Color(0xFF111114),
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
        insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 24),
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
            color: isDark ? Colors.white.withValues(alpha: 0.7) : const Color(0xFF111114),
            width: 1.8,
          ),
        ),
        errorBorder: AppShapes.inputError(scheme),
        focusedErrorBorder: AppShapes.inputErrorFocused(scheme),
        disabledBorder: AppShapes.inputDisabled(scheme),
      ),

      // Buttons: actions are always pills, main color #111114 across the board.
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: AppShapes.button,
          backgroundColor: const Color(0xFF111114),
          foregroundColor: Colors.white,
          side: isDark
              ? BorderSide(
                  color: Colors.white.withValues(alpha: 0.22),
                  width: 1.2,
                )
              : null,
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          shape: AppShapes.button,
          backgroundColor: const Color(0xFF111114),
          foregroundColor: Colors.white,
          side: isDark
              ? BorderSide(
                  color: Colors.white.withValues(alpha: 0.22),
                  width: 1.2,
                )
              : null,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          shape: AppShapes.button,
          foregroundColor: isDark ? Colors.white : const Color(0xFF111114),
          side: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.25)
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
      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        shape: CircleBorder(),
        backgroundColor: Color(0xFF111114),
        foregroundColor: Colors.white,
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
    );
  }
}
