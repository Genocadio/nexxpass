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

  // Seed color: secure indigo/slate
  static const Color _seedColor = Color(0xFF1E3A8A);

  static final ThemeData lightTheme = _build(Brightness.light);
  static final ThemeData darkTheme = _build(Brightness.dark);

  static ThemeData _build(Brightness brightness) {
    final scheme = ColorScheme.fromSeed(
      seedColor: _seedColor,
      brightness: brightness,
    );
    final isDark = brightness == Brightness.dark;

    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: scheme.surface,

      appBarTheme: AppBarTheme(
        centerTitle: true,
        elevation: 0,
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
        surfaceTintColor: Colors.transparent,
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
        focusedBorder: AppShapes.inputFocused(scheme),
        errorBorder: AppShapes.inputError(scheme),
        focusedErrorBorder: AppShapes.inputErrorFocused(scheme),
        disabledBorder: AppShapes.inputDisabled(scheme),
      ),

      // Buttons: actions are always pills.
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(shape: AppShapes.button),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          shape: AppShapes.button,
          side: BorderSide(color: scheme.outline),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(shape: AppShapes.button),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        shape: const CircleBorder(),
        backgroundColor: scheme.primary,
        foregroundColor: scheme.onPrimary,
      ),

      // Overlays: dialogs, menus and sheets are `lg`/`xl`.
      dialogTheme: DialogThemeData(shape: AppShapes.overlay),
      popupMenuTheme: PopupMenuThemeData(
        shape: AppShapes.overlay,
        color: scheme.surfaceContainerLow,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        shape: AppShapes.sheet,
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: AppShapes.snackbar,
        backgroundColor: scheme.inverseSurface,
        contentTextStyle: TextStyle(color: scheme.onInverseSurface),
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
