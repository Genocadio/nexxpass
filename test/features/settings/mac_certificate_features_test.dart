import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/features/settings/providers/settings_provider.dart';
import 'package:nexxpass/services/system_theme_service.dart';

/// Settings that need an Apple developer certificate stay hidden on a macOS
/// copy without one (docs/macos-no-devlicense.md).
void main() {
  tearDown(() {
    SystemThemeService.macTeamSigned.value = false;
    SystemThemeService.macDebugBuild.value = false;
  });

  (bool, bool) read({required bool teamSigned, required bool debug}) {
    SystemThemeService.macTeamSigned.value = teamSigned;
    SystemThemeService.macDebugBuild.value = debug;
    final container = ProviderContainer();
    addTearDown(container.dispose);
    return (
      container.read(systemAutofillAvailableProvider),
      container.read(biometricUnlockAvailableProvider),
    );
  }

  test('an unsigned release copy hides AutoFill and Touch ID unlock', () {
    final expected = !Platform.isMacOS; // other platforms are unaffected
    expect(read(teamSigned: false, debug: false), (expected, expected));
  });

  test('a Debug copy keeps Touch ID unlock, not system AutoFill', () {
    expect(read(teamSigned: false, debug: true), (!Platform.isMacOS, true));
  });

  test('a team-signed copy offers both', () {
    expect(read(teamSigned: true, debug: false), (true, true));
  });

  test('the answer follows the native side live', () async {
    if (!Platform.isMacOS) return;
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final seen = <bool>[];
    container.listen(
      systemAutofillAvailableProvider,
      (_, next) => seen.add(next),
      fireImmediately: true,
    );
    SystemThemeService.macTeamSigned.value = true;
    await container.pump(); // Riverpod hands the change on asynchronously
    expect(seen, [false, true]);
  });
}
