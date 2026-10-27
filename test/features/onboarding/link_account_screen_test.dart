import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/features/onboarding/screens/link_account_screen.dart';
import 'package:nexxpass/services/qr_scanner.dart';
import 'package:nexxpass/services/sync/account_recovery_service.dart';
import 'package:nexxpass/services/sync/sync_crypto.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/qr_scanner_fake.dart';
import '../../helpers/vault_service_fake.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeQrScanner fakeQr;
  late FakeVaultService fakeVault;
  const testPassword = 'Password123!';
  const wrongPassword = 'WrongPassword456!';

  final sampleData = AccountRecoveryData(
    accountId: '2REqc-kK7GUHIFSszFynwvQy7nEHzE8HBSuZovTHtNQ',
    identityPrivateKey: '5bJz5CbJSaX22pzNhwg_ms3ImScI6GeJBxUDEfK8qoI',
    serverUrl: 'https://pass.nexxserve.dev',
    createdAt: 1793033541716,
  );

  setUp(() {
    fakeQr = FakeQrScanner();
    fakeVault = FakeVaultService();
    QrScanner.instance = fakeQr;
    VaultService.instance = fakeVault;

    AccountRecoveryService.pbkdf2Iterations = 100;
    SettingsStore.syncAccountId = '';
    SettingsStore.syncIdentityPrivateKey = '';
    SettingsStore.syncEnabled = false;
    SettingsStore.syncServerUrl = 'https://pass.nexxserve.dev';
  });

  tearDown(() {
    QrScanner.instance = const CameraQrScanner();
    VaultService.instance = RustVaultService();
    AccountRecoveryService.pbkdf2Iterations = 100000;
  });

  group('LinkAccountScreen - Existing Account Onboarding', () {
    testWidgets('Renders pairing QR code and options', (tester) async {
      tester.view.physicalSize = const Size(1200, 2400);
      addTearDown(() => tester.view.resetPhysicalSize());

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: LinkAccountScreen(enablePolling: false),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Existing Account'), findsOneWidget);
      expect(find.text('Pair with Active Device'), findsOneWidget);
      expect(find.text('RESTORE OPTIONS'), findsOneWidget);
      expect(find.text('Scan QR Code'), findsOneWidget);
      expect(find.text('Import Recovery File'), findsOneWidget);
    });

    testWidgets(
        'Scanned QR code prompts for Master Password and initializes local vault',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 2400);
      addTearDown(() => tester.view.resetPhysicalSize());

      fakeQr.result =
          'nexxpass://pair?server=${Uri.encodeComponent("https://pass.nexxserve.dev")}&account=${Uri.encodeComponent(sampleData.accountId)}';

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: LinkAccountScreen(enablePolling: false),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tap Scan QR Code
      await tester.ensureVisible(find.text('Scan QR Code'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Scan QR Code'));
      await tester.pumpAndSettle();

      // Master Password Dialog opens
      expect(find.text('Enter Master Password'), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);

      // Enter master password
      await tester.enterText(find.byType(TextField), testPassword);
      await tester.pumpAndSettle();

      // Submit
      await tester.tap(find.text('Restore & Sync Vault'));
      await tester.pumpAndSettle();

      // Verify local vault initialized and sync account configured
      expect(fakeVault.isUnlocked(), isTrue);
      expect(SettingsStore.syncAccountId, sampleData.accountId);
      expect(SettingsStore.syncEnabled, isTrue);
    });

    testWidgets(
        'Importing encrypted recovery file validates password and restores vault',
        (tester) async {
      // Generate encrypted recovery backup
      late Uint8List recoveryBytes;
      await tester.runAsync(() async {
        recoveryBytes =
            await AccountRecoveryService.instance.exportEncryptedRecovery(
          masterPassword: testPassword,
          customData: sampleData,
        );
      });

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: LinkAccountScreen(
              initialRecoveryBytes: recoveryBytes,
              enablePolling: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Decrypt dialog opened
      expect(find.text('Decrypt Recovery File'), findsOneWidget);

      // 1. Try wrong password
      await tester.enterText(find.byType(TextField), wrongPassword);
      await tester.pumpAndSettle();

      await tester.runAsync(() async {
        await tester.tap(find.text('Decrypt & Restore'));
        await Future.delayed(const Duration(milliseconds: 150));
      });
      await tester.pumpAndSettle();

      expect(
        find.text('Incorrect master password. Please verify and try again.'),
        findsOneWidget,
      );
      expect(fakeVault.isUnlocked(), isFalse);

      // 2. Enter correct password
      await tester.enterText(find.byType(TextField), testPassword);
      await tester.pumpAndSettle();

      await tester.runAsync(() async {
        await tester.tap(find.text('Decrypt & Restore'));
        await Future.delayed(const Duration(milliseconds: 150));
      });
      await tester.pumpAndSettle();

      // Successfully decrypted & applied
      expect(fakeVault.isUnlocked(), isTrue);
      expect(SettingsStore.syncAccountId, sampleData.accountId);
      expect(SettingsStore.syncIdentityPrivateKey, sampleData.identityPrivateKey);
      expect(SettingsStore.syncEnabled, isTrue);
    });

    test('SyncCrypto 6-digit PIN pairing payload encrypt and decrypt roundtrip', () async {
      const pin = '482910';
      const deviceId = 'e2b34a65-1d18-472e-836f-87002061f5f3';
      final payload = {
        'account_id': sampleData.accountId,
        'identity_key': sampleData.identityPrivateKey,
        'server_url': sampleData.serverUrl,
      };

      final encrypted = await SyncCrypto.encryptPairingPayload(
        pin: pin,
        deviceId: deviceId,
        payload: payload,
      );

      expect(encrypted, isNotEmpty);
      expect(encrypted.split('.').length, 3);

      // Decrypt with correct PIN
      final decrypted = await SyncCrypto.decryptPairingPayload(
        pin: pin,
        deviceId: deviceId,
        encryptedString: encrypted,
      );

      expect(decrypted['account_id'], sampleData.accountId);
      expect(decrypted['identity_key'], sampleData.identityPrivateKey);
      expect(decrypted['server_url'], sampleData.serverUrl);

      // Wrong PIN fails decryption
      expect(
        () => SyncCrypto.decryptPairingPayload(
          pin: '999999',
          deviceId: deviceId,
          encryptedString: encrypted,
        ),
        throwsA(isA<Exception>()),
      );
    });

    test('SyncCrypto direct X25519 pairing payload encrypt and decrypt roundtrip (no PIN required)', () async {
      await SyncCrypto.instance.init();
      final targetXPub = await SyncCrypto.instance.deviceX25519PublicKeyBase64Url;

      final payload = {
        'account_id': sampleData.accountId,
        'identity_key': sampleData.identityPrivateKey,
        'server_url': sampleData.serverUrl,
      };

      final encrypted = await SyncCrypto.encryptPairingPayloadWithPublicKey(
        remoteX25519PubB64u: targetXPub,
        payload: payload,
      );

      expect(encrypted, startsWith('x25519.'));
      expect(encrypted.split('.').length, 5);

      final decrypted = await SyncCrypto.instance.decryptPairingPayloadWithPrivateKey(encrypted);
      expect(decrypted['account_id'], sampleData.accountId);
      expect(decrypted['identity_key'], sampleData.identityPrivateKey);
      expect(decrypted['server_url'], sampleData.serverUrl);
    });
  });
}
