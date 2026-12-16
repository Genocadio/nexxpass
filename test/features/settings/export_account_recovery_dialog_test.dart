import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/features/settings/widgets/export_account_recovery_dialog.dart';
import 'package:nexxpass/services/sync/account_recovery_service.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/recovery_rust_api_fake.dart';
import '../../helpers/vault_service_fake.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(initializeRecoveryRustApiFake);

  late FakeVaultService fakeVault;
  const masterPassword = 'MasterPassword123!';

  setUp(() async {
    SettingsStore.syncSecretsReadOverride = () async => null;
    SettingsStore.syncSecretsWriteOverride = (_) async {};
    AccountRecoveryService.pbkdf2Iterations = 100;
    AccountRecoveryService.argon2MemoryKiB = 8192;
    AccountRecoveryService.argon2Iterations = 1;
    AccountRecoveryService.argon2Parallelism = 1;
    fakeVault = FakeVaultService(
      hasVault: true,
      unlockPassword: masterPassword,
    );
    await fakeVault.unlockVault(encodeMasterPassword(masterPassword));
    VaultService.instance = fakeVault;

    SettingsStore.syncAccountId = 'test-account-id';
    SettingsStore.syncIdentityPrivateKey = 'test-identity-private-key';
    SettingsStore.syncServerUrl = 'https://pass.nexxserve.dev';
    SettingsStore.syncEnabled = true;
  });

  tearDown(() {
    SettingsStore.syncSecretsReadOverride = null;
    SettingsStore.syncSecretsWriteOverride = null;
    AccountRecoveryService.pbkdf2Iterations = 100000;
    AccountRecoveryService.argon2MemoryKiB = 65_536;
    AccountRecoveryService.argon2Iterations = 3;
    AccountRecoveryService.argon2Parallelism = 1;
    VaultService.instance = RustVaultService();
  });

  Widget buildTestApp(Widget dialog) {
    return MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () =>
                  showDialog<void>(context: context, builder: (_) => dialog),
              child: const Text('Open Dialog'),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets(
    'ExportAccountRecoveryDialog requires master password and rejects invalid input',
    (tester) async {
      await tester.pumpWidget(
        buildTestApp(const ExportAccountRecoveryDialog()),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Open Dialog'));
      await tester.pumpAndSettle();

      expect(find.text('Export Account Recovery'), findsOneWidget);
      expect(
        find.text(
          'Protected by your Master Password. Biometric unlock cannot be used for recovery exports.',
        ),
        findsOneWidget,
      );

      final exportButton = find.byKey(
        const Key('recovery_export_submit_button'),
      );
      expect(tester.widget<FilledButton>(exportButton).onPressed, isNull);

      // Enter wrong password
      final passField = find.byKey(const Key('recovery_master_password_field'));
      await tester.enterText(passField, 'WrongPassword!');
      await tester.pumpAndSettle();

      expect(tester.widget<FilledButton>(exportButton).onPressed, isNotNull);
      await tester.tap(exportButton);
      await tester.pumpAndSettle();

      expect(
        find.text('Incorrect password. Please try again.'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'ExportAccountRecoveryDialog successfully generates encrypted backup file',
    (tester) async {
      String? exportedFileName;
      Uint8List? exportedBytes;

      await tester.pumpWidget(
        buildTestApp(
          ExportAccountRecoveryDialog(
            onSaveFile: (fileName, bytes) async {
              exportedFileName = fileName;
              exportedBytes = bytes;
              return '/fake/path/$fileName';
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Open Dialog'));
      await tester.pumpAndSettle();

      final passField = find.byKey(const Key('recovery_master_password_field'));
      await tester.enterText(passField, masterPassword);
      await tester.pumpAndSettle();

      final exportButton = find.byKey(
        const Key('recovery_export_submit_button'),
      );
      await tester.runAsync(() async {
        await tester.tap(exportButton);
        // Wait briefly for crypto to finish on the real event loop
        await Future<void>.delayed(const Duration(milliseconds: 500));
      });
      await tester.pumpAndSettle();

      expect(exportedFileName, startsWith('nexxpass_account_recovery_'));
      expect(exportedFileName, endsWith('.nxprec'));
      expect(exportedBytes, isNotNull);
      expect(exportedBytes!.length, greaterThan(60));

      // Verify the exported bytes can be imported with AccountRecoveryService
      final recoveryData = await tester.runAsync(() async {
        return await AccountRecoveryService.instance.importEncryptedRecovery(
          fileBytes: exportedBytes!,
          masterPassword: masterPassword,
        );
      });

      expect(recoveryData, isNotNull);
      expect(recoveryData!.accountId, 'test-account-id');
      expect(recoveryData.identityPrivateKey, 'test-identity-private-key');
      expect(recoveryData.serverUrl, 'https://pass.nexxserve.dev');
    },
  );
}
