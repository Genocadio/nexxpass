import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:nexxpass/app/app.dart';
import 'package:nexxpass/core/rust/frb_generated.dart';
import 'package:nexxpass/features/passkey/passkey_ceremony.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../test/helpers/passkey_platform_service_fake.dart';
import '_shared.dart';

const _masterPassword = 'MasterPass12345';

/// A realistic WebAuthn `PublicKeyCredentialCreationOptions` JSON.
String _creationJson() => jsonEncode({
      'rp': {'id': 'example.com', 'name': 'Example'},
      'user': {
        'id': 'dXNlci0x',
        'name': 'ada@example.com',
        'displayName': 'Ada',
      },
      'challenge': 'Y2hhbGxlbmdlLTEyMzQ1Njc4OTA',
      'pubKeyCredParams': [
        {'type': 'public-key', 'alg': -7},
      ],
      'authenticatorSelection': {
        'residentKey': 'required',
        'userVerification': 'preferred',
      },
    });

Map<String, Object?> _request() => {
      'flow': 'create',
      'requestJson': _creationJson(),
      'origin': 'https://example.com',
      'rpId': 'example.com',
    };

/// Pumps frames until [done] is true, bounded in real time (Argon2id unlock
/// takes tens of seconds on an emulator).
Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() done, {
  Duration timeout = const Duration(minutes: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 400));
    if (done()) return;
  }
  fail('Timed out waiting for condition');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'On-device passkey create: unlocked, then locked → unlock by password',
      (WidgetTester tester) async {
    await RustLib.init();
    await deleteVaultAtAppDocuments();

    // Real Rust vault + real ceremony logic; only the Kotlin completion
    // channel is faked so the handed-back response can be asserted.
    final platform = FakePasskeyPlatformService();
    final controller = PasskeyCeremonyController(platform: platform);
    PasskeyCeremonyController.instance = controller;
    addTearDown(() => PasskeyCeremonyController.instance =
        PasskeyCeremonyController());

    await tester.pumpWidget(const ProviderScope(child: NexxPassApp()));

    // ── Create the vault through the real UI ────────────────────────────
    await pumpUntil(tester, () => tester.any(find.text('Get Started')));
    await tester.tap(find.text('Get Started'));
    await pumpUntil(
        tester, () => tester.any(find.text('Choose a master password')));
    Finder field(String label) => find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == label);
    await tester.enterText(field('Master password'), _masterPassword);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.enterText(field('Confirm master password'), _masterPassword);
    await tester.pump(const Duration(milliseconds: 500));
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump(const Duration(milliseconds: 500));
    final acknowledge = find.byType(Checkbox);
    await tester.ensureVisible(acknowledge);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(acknowledge);
    await tester.pump(const Duration(milliseconds: 300));
    final createButton = find.widgetWithText(FilledButton, 'Create Vault');
    await tester.ensureVisible(createButton);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(createButton);
    await pumpUntil(tester, () => tester.any(find.byType(ActionChip)));

    // ── 1. Unlocked vault: standalone create ────────────────────────────
    final first = controller.handleRequest(_request());
    await pumpUntil(
        tester, () => platform.lastCreate != null || platform.cancelCount > 0);
    expect(platform.cancelCount, 0, reason: 'ceremony must not cancel');
    final created = jsonDecode(platform.lastCreate!) as Map<String, dynamic>;
    expect(created['id'], isNotEmpty);
    expect(created['response'], isNotNull);
    await tester.pump(const Duration(seconds: 1));
    await first;
    expect(controller.state.status, PasskeyCeremonyStatus.idle);

    // The credential is now discoverable in the real vault.
    final found = await VaultService.instance.discoverPasskeys('example.com');
    expect(found, hasLength(1));

    // ── 2. Locked vault: ceremony asks to unlock, then completes ────────
    await VaultService.instance.lockVault();
    platform.lastCreate = null;
    final second = controller.handleRequest(_request());
    await pumpUntil(tester,
        () => controller.state.status == PasskeyCeremonyStatus.needsUnlock);
    // Overlay should present the unlock card.
    expect(find.byType(TextField), findsWidgets);

    final unlocking = controller.submitPassword(_masterPassword);
    await pumpUntil(
        tester,
        () =>
            controller.state.status == PasskeyCeremonyStatus.chooseTarget ||
            platform.lastCreate != null ||
            platform.cancelCount > 0);
    if (controller.state.status == PasskeyCeremonyStatus.chooseTarget) {
      // Only a login can be an attach target; take the standalone path.
      unawaited(controller.chooseTarget(null));
      await pumpUntil(tester, () => platform.lastCreate != null);
    }
    expect(platform.cancelCount, 0);
    expect(platform.lastCreate, isNotNull);
    await tester.pump(const Duration(seconds: 1));
    await unlocking;
    await second;

    final both = await VaultService.instance.discoverPasskeys('example.com');
    expect(both, hasLength(2));
  });
}

void unawaited(Future<void> f) {}
