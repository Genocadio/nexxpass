// Test suite for passkey ceremony flows, covering locked and unlocked vault scenarios.
//
// This file adds comprehensive tests that verify:
//   1. Unlock flow (master‑password and biometric) when the vault is locked.
//   2. Direct flow when the vault is already unlocked.
//   3. Adding a passkey to an existing login entry.
//   4. Creating a new standalone passkey entry.
//
// The tests reuse the existing fake services:
//   * FakeVaultService
//   * FakePasskeyPlatformService
//   * FakeBiometricUnlockService
//   * FakePasskeyPlatformService
//
// They also exercise the UI overlay (`PasskeyCeremonyOverlay`).

import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/passkey/passkey_ceremony.dart';
import 'package:nexxpass/features/passkey/passkey_ceremony_overlay.dart';
import 'package:nexxpass/services/vault_service.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../helpers/biometric_unlock_service_fake.dart';
import '../../helpers/passkey_platform_service_fake.dart';
import '../../helpers/vault_service_fake.dart';

void main() {
  late FakeVaultService fakeVault;
  late FakePasskeyPlatformService fakePlatform;
  late PasskeyCeremonyController controller;

  setUp(() async {
    fakeVault = FakeVaultService();
    // Unlock temporarily to create a folder, then lock.
    await fakeVault.unlockVault(encodeMasterPassword('testpassword123'));
    await fakeVault.addFolder(name: 'Personal');
    await fakeVault.lockVault();
    fakePlatform = FakePasskeyPlatformService();
    final biometricService = FakeBiometricUnlockService(available: true);
    // Enroll biometric using the master password.
    final biometricSeal = await biometricService.enroll(
      secret: encodeMasterPassword('testpassword123'),
      allowDeviceCredential: true,
    );
    await fakeVault.saveBiometricMeta(
      keyAlias: biometricSeal.keyAlias,
      gcmIv: biometricSeal.iv,
      wrappedSecret: biometricSeal.wrappedSecret,
      enrolledAt: biometricSeal.enrolledAt,
      backing: biometricSeal.backing,
    );
    // Ensure the vault reports a biometric slot exists for the controller checks.
    fakeVault.hasBiometricSlot = true;

    controller = PasskeyCeremonyController(
      platform: fakePlatform,
      biometric: biometricService,
    );
    PasskeyCeremonyController.instance = controller;
    VaultService.instance = fakeVault;
  });

  tearDown(() {
    // Restore real implementations.
    VaultService.instance = RustVaultService();
    PasskeyCeremonyController.instance = PasskeyCeremonyController();
  });

  // Helper to pump the overlay.
  Future<void> pumpOverlay(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(home: Scaffold(body: PasskeyCeremonyOverlay())),
      ),
    );
    await tester.pumpAndSettle();
  }

  // Helper to start a create flow.
  Future<void> startCreate() async {
    await controller.handleRequest(const {
      'flow': 'create',
      'requestJson': '{"rp":{"id":"example.com"}}',
      'origin': 'https://example.com',
      'rpId': 'example.com',
    });
  }

  testWidgets(
    'locked vault – unlock with password then attach to existing login',
    (tester) async {
      // Create a login record that will appear as a candidate.
      final loginUuid = await fakeVault.addRecord(
        rust.NewRecord(
          title: 'Example login',
          username: 'ada@example.com',
          password: 'hunter2',
          url: 'https://example.com',
          tags: const [],
          recordType: rust.RecordType.login,
          uris: const [],
        ),
      );

      // Start the ceremony; vault is locked → needsUnlock.
      await startCreate();
      expect(controller.state.status, PasskeyCeremonyStatus.needsUnlock);

      await pumpOverlay(tester);
      // Unlock using password.
      await controller.submitPassword('testpassword123');
      await tester.pumpAndSettle();
      // The ceremony should now find candidates and move to chooseTarget.
      expect(controller.state.status, PasskeyCeremonyStatus.chooseTarget);
      // UI reflects the attach picker.
      expect(find.text('Save passkey for'), findsOneWidget);
      expect(find.text('Example login'), findsOneWidget);
      // Choose the existing login.
      await tester.tap(find.text('Example login'));
      await tester.pumpAndSettle();
      // The fake vault should have recorded the attachment.
      expect(fakeVault.lastRegisteredRecordUuid, loginUuid);
      expect((await fakeVault.getRecord(loginUuid)).passkey, isNotNull);
      // Success card disappears after the auto‑dismiss delay.
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(find.text('Save passkey for'), findsNothing);
    },
  );

  testWidgets(
    'locked vault – unlock with biometric then create standalone entry',
    (tester) async {
      // No existing login records – the ceremony will go straight to creation.
      await startCreate();
      expect(controller.state.status, PasskeyCeremonyStatus.needsUnlock);

      await pumpOverlay(tester);
      // Unlock via biometric.
      final unlockFuture = controller.submitBiometric();
      await tester.pump(const Duration(milliseconds: 50));
      expect(controller.state.status, PasskeyCeremonyStatus.done);
      // Verify a new record was created (the fake vault records the last UUID).
      expect(fakeVault.lastRegisteredRecordUuid, isNull); // standalone create
      expect(fakeVault.lastRegisteredOrigin, 'https://example.com');
      expect(fakeVault.lastRegisteredFolderUuid, isNotNull);
      // Dismiss success.
      await tester.pump(const Duration(seconds: 1));
      await unlockFuture;
      await tester.pump();
      expect(find.text('Done'), findsNothing);
    },
  );

  testWidgets('unlocked vault – attach to existing login entry', (
    tester,
  ) async {
    // Unlock the vault manually.
    await fakeVault.unlockVault(encodeMasterPassword('testpassword123'));
    // Seed a login record.
    final loginUuid = await fakeVault.addRecord(
      rust.NewRecord(
        title: 'Example login',
        username: 'ada@example.com',
        password: 'hunter2',
        url: 'https://example.com',
        tags: const [],
        recordType: rust.RecordType.login,
        uris: const [],
      ),
    );

    await startCreate();
    // Vault already unlocked → should jump directly to chooseTarget.
    expect(controller.state.status, PasskeyCeremonyStatus.chooseTarget);
    await pumpOverlay(tester);
    await tester.tap(find.text('Example login'));
    await tester.pumpAndSettle();
    expect(fakeVault.lastRegisteredRecordUuid, loginUuid);
    expect((await fakeVault.getRecord(loginUuid)).passkey, isNotNull);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
  });

  testWidgets('unlocked vault – create new standalone entry', (tester) async {
    await fakeVault.unlockVault(encodeMasterPassword('testpassword123'));
    // No existing logins.
    final ceremony = startCreate();
    await tester.pump(const Duration(milliseconds: 50));
    expect(controller.state.status, PasskeyCeremonyStatus.done);
    expect(fakeVault.lastRegisteredRecordUuid, isNull); // standalone create
    expect(fakeVault.lastRegisteredOrigin, 'https://example.com');
    expect(fakeVault.lastRegisteredFolderUuid, isNotNull);
    await tester.pump(const Duration(seconds: 1));
    await ceremony;
  });
}
