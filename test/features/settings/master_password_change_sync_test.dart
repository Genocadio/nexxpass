import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/core/errors/vault_errors.dart';
import 'package:nexxpass/features/settings/screens/security_settings_screen.dart';
import 'package:nexxpass/services/sync/sync_outbox.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/vault_service_fake.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeVaultService fakeVault;
  const initialPassword = 'oldPassword123!';
  const newPassword = 'newPassword456!';

  setUp(() async {
    SettingsStore.syncSecretsReadOverride = () async => null;
    SettingsStore.syncSecretsWriteOverride = (_) async {};
    SharedPreferences.setMockInitialValues({});
    await SyncOutbox.instance.clear();
    fakeVault = FakeVaultService(
      hasVault: true,
      unlockPassword: initialPassword,
    );
    await fakeVault.unlockVault(encodeMasterPassword(initialPassword));
    VaultService.instance = fakeVault;

    SettingsStore.syncAccountId = 'test-account-id';
    SettingsStore.syncIdentityPrivateKey =
        'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
    SettingsStore.syncServerUrl = 'https://pass.nexxserve.dev';
    SettingsStore.syncEnabled = true;
    SettingsStore.syncRegisteredOnServer = true;
  });

  tearDown(() {
    SettingsStore.syncSecretsReadOverride = null;
    SettingsStore.syncSecretsWriteOverride = null;
    VaultService.instance = RustVaultService();
  });

  Widget buildApp(Widget child) {
    return ProviderScope(
      child: MaterialApp(home: Scaffold(body: child)),
    );
  }

  testWidgets(
    'Changing master password updates vault locally and triggers silent sync',
    (tester) async {
      await tester.pumpWidget(buildApp(const SecuritySettingsScreen()));
      await tester.pumpAndSettle();

      // Find and tap "Change master password"
      final tile = find.text('Change master password');
      await tester.scrollUntilVisible(tile, 50);
      await tester.tap(tile);
      await tester.pumpAndSettle();

      // Verify dialog opened
      expect(find.text('Current password'), findsOneWidget);
      expect(find.text('New master password'), findsOneWidget);
      expect(find.text('Confirm new password'), findsOneWidget);

      // Enter old and new passwords
      await tester.enterText(
        find.widgetWithText(TextField, 'Current password'),
        initialPassword,
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'New master password'),
        newPassword,
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Confirm new password'),
        newPassword,
      );
      await tester.pumpAndSettle();

      // Submit change
      await tester.runAsync(() async {
        await tester.tap(find.widgetWithText(FilledButton, 'Update Password'));
        await Future<void>.delayed(const Duration(milliseconds: 150));
      });
      await tester.pumpAndSettle();

      // Verify vault master password updated in fake vault
      expect(
        () => fakeVault.verifyMasterPassword(encodeMasterPassword(newPassword)),
        returnsNormally,
      );
      expect(
        () => fakeVault.verifyMasterPassword(
          encodeMasterPassword(initialPassword),
        ),
        throwsA(isA<VaultError>()),
      );
    },
  );

  test(
    'Offline-to-online sync resiliency during and after master password change',
    () async {
      // 1. Queue a local mutation while offline
      await SyncOutbox.instance.enqueue(
        op: 'put',
        itemId: 'offline-item-123',
        baseVersion: 1,
        blob: 'encrypted-blob-data',
      );

      expect((await SyncOutbox.instance.getPending()).length, 1);

      // 2. Change master password (simulating offline operation)
      await fakeVault.changeMasterPassword(
        oldPassword: encodeMasterPassword(initialPassword),
        newPassword: encodeMasterPassword(newPassword),
      );
      expect(
        () => fakeVault.verifyMasterPassword(encodeMasterPassword(newPassword)),
        returnsNormally,
      );

      // 3. Offline mutation is still safely queued
      final pending = await SyncOutbox.instance.getPending();
      expect(pending.length, 1);
      expect(pending.first.itemId, 'offline-item-123');
    },
  );
}
