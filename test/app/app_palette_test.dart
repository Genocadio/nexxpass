// One palette across NexxPass (60-30-10): the app, its desktop tokens and the
// browser extension agree on every shared colour, in light and dark mode.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexxpass/app/theme.dart';
import 'package:nexxpass/app/tokens.dart';
import 'package:nexxpass/widgets/macos_ui_ref_kit.dart';

Map<String, String> _cssVars(String css, {required bool dark}) {
  final darkStart = css.indexOf('@media (prefers-color-scheme: dark)');
  final block = dark
      ? css.substring(darkStart, css.indexOf('}\n}', darkStart))
      : css.substring(css.indexOf(':root {'), darkStart);
  return {
    for (final m in RegExp(r'--([\w-]+):\s*([^;]+);').allMatches(block))
      m.group(1)!: m.group(2)!.trim().toUpperCase(),
  };
}

String _hex(Color c) =>
    '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

void main() {
  final css = File('browser_extension/src/popup/popup.css').readAsStringSync();

  for (final isDark in [false, true]) {
    final mode = isDark ? 'dark' : 'light';
    final v = _cssVars(css, dark: isDark);

    test('$mode: app palette matches the browser extension', () {
      expect(_hex(AppPalette.canvas(isDark)), v['canvas-bg']);
      expect(_hex(AppPalette.surface(isDark)), v['surface']);
      expect(_hex(AppPalette.ink(isDark)), v['ink']);
      expect(_hex(AppPalette.accent(isDark)), v['accent']);
      expect(_hex(AppPalette.onAccent(isDark)), v['on-accent']);
      expect(_hex(AppPalette.green(isDark)), v['green']);
      expect(_hex(AppPalette.amber(isDark)), v['amber']);
      expect(_hex(AppPalette.red(isDark)), v['red']);
    });

    test('$mode: default theme uses the brand as its only accent', () {
      final t = AppTheme.build(
        brightness: isDark ? Brightness.dark : Brightness.light,
      );
      expect(t.colorScheme.primary, AppPalette.accent(isDark));
      expect(t.colorScheme.onPrimary, AppPalette.onAccent(isDark));
      expect(t.colorScheme.onSurface, AppPalette.ink(isDark));
      expect(t.colorScheme.surface, AppPalette.surface(isDark));
      expect(t.scaffoldBackgroundColor, AppPalette.canvas(isDark));
      expect(t.colorScheme.error, AppPalette.red(isDark));
    });

    test('$mode: a picked accent changes only the accent', () {
      final t = AppTheme.build(
        brightness: isDark ? Brightness.dark : Brightness.light,
        accentColor: const Color(0xFF007AFF),
      );
      expect(t.colorScheme.primary, const Color(0xFF007AFF));
      expect(t.colorScheme.surface, AppPalette.surface(isDark));
      expect(t.scaffoldBackgroundColor, AppPalette.canvas(isDark));
    });

    test('$mode: desktop tokens follow the palette', () {
      expect(MacosUiTokens.accent(isDark), AppPalette.accent(isDark));
      expect(MacosUiTokens.canvasBackground(isDark), AppPalette.canvas(isDark));
      expect(MacosUiTokens.windowBackdropGradient(isDark).colors.toSet(), {
        AppPalette.canvas(isDark),
      });
    });
  }

  test('no tinted surfaces or off-palette accents left in lib/', () {
    // The old navy surfaces, pastel backdrop and blue/purple accents.
    const banned = [
      '181824',
      '181C2C',
      '14141E',
      '141622',
      '0B0C12',
      'F7F8FC',
      '0A0F22',
      'C9DCFF',
      'E6D9FF',
      'FFDCD2',
      '0A63D6',
      '4F8BFF',
      '818CF8',
      '6366F1',
      '38BDF8',
      'B46EFA',
      '7C3AED',
      '4F46E5',
    ];
    final allowed = {'preferences_settings_screen.dart'}; // accent picker
    final hits = <String>[];
    for (final f in Directory(
      'lib',
    ).listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart') || allowed.any(f.path.endsWith)) continue;
      final text = f.readAsStringSync().toUpperCase();
      for (final h in banned) {
        if (text.contains('0XFF$h')) hits.add('${f.path}: #$h');
      }
    }
    expect(hits, isEmpty);
  });
}
