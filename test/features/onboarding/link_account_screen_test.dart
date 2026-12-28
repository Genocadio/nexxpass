import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/features/onboarding/screens/link_account_screen.dart';
import 'package:nexxpass/services/qr_scanner.dart';
import 'package:nexxpass/services/sync/account_recovery_service.dart';
import 'package:nexxpass/services/sync/sync_crypto.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/qr_scanner_fake.dart';
import '../../helpers/recovery_rust_api_fake.dart';
import '../../helpers/vault_service_fake.dart';

class _SyncKeyLoadingFakeVaultService extends FakeVaultService {
  final String _syncVaultKey = SyncCrypto.base64UrlNoPad(
    List<int>.filled(32, 7),
  );

  @override
  Future<void> unlockVault(
    Uint8List password, {
    Uint8List? fallbackPassword,
  }) async {
    await super.unlockVault(password, fallbackPassword: fallbackPassword);
    await SettingsStore.setSyncVaultKeySecure(_syncVaultKey);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(initializeRecoveryRustApiFake);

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
    SettingsStore.syncSecretsReadOverride = () async => null;
    SettingsStore.syncSecretsWriteOverride = (_) async {};
    fakeQr = FakeQrScanner();
    fakeVault = FakeVaultService();
    QrScanner.instance = fakeQr;
    VaultService.instance = fakeVault;

    AccountRecoveryService.pbkdf2Iterations = 100;
    AccountRecoveryService.argon2MemoryKiB = 8192;
    AccountRecoveryService.argon2Iterations = 1;
    AccountRecoveryService.argon2Parallelism = 1;
    SettingsStore.syncAccountId = '';
    SettingsStore.syncIdentityPrivateKey = '';
    SettingsStore.syncEnabled = false;
    SettingsStore.syncRegisteredOnServer = false;
    SettingsStore.syncServerUrl = 'https://pass.nexxserve.dev';
  });

  tearDown(() async {
    // Clear the seeded key while the write override is still installed.
    await SettingsStore.setSyncVaultKeySecure('');
    SettingsStore.syncRegisteredOnServer = false;
    SettingsStore.syncSecretsReadOverride = null;
    SettingsStore.syncSecretsWriteOverride = null;
    QrScanner.instance = const CameraQrScanner();
    VaultService.instance = RustVaultService();
    AccountRecoveryService.pbkdf2Iterations = 100000;
    AccountRecoveryService.argon2MemoryKiB = 65_536;
    AccountRecoveryService.argon2Iterations = 3;
    AccountRecoveryService.argon2Parallelism = 1;
  });

  group('LinkAccountScreen - Existing Account Onboarding', () {
    testWidgets('Renders pairing QR code and options', (tester) async {
      tester.view.physicalSize = const Size(1200, 2400);
      addTearDown(() => tester.view.resetPhysicalSize());

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(home: LinkAccountScreen(enablePolling: false)),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Existing Account'), findsOneWidget);
      // A phone leads with scanning the other device's code; its own code
      // (and its pairing session) waits until asked for.
      expect(find.text('Scan your other device'), findsOneWidget);
      final scan = tester.getTopLeft(
        find.byKey(const Key('link_scan_primary')),
      );
      final show = tester.getTopLeft(find.byKey(const Key('link_show_code')));
      expect(scan.dy, lessThan(show.dy));
      expect(find.text('Pair with Active Device'), findsNothing);
      expect(find.byType(QrImageView), findsNothing);
      expect(find.text('RESTORE OPTIONS'), findsOneWidget);
      expect(find.text('Import Recovery File'), findsOneWidget);

      await tester.tap(find.byKey(const Key('link_show_code')));
      await tester.pumpAndSettle();
      expect(find.text('Pair with Active Device'), findsOneWidget);
      expect(find.byKey(const Key('link_scan_instead')), findsOneWidget);
    });

    testWidgets(
      'Scanned QR code prompts for Master Password and initializes local vault',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 2400);
        addTearDown(() => tester.view.resetPhysicalSize());

        fakeQr.result =
            'nexxpass://pair?server=${Uri.encodeComponent("https://pass.nexxserve.dev")}&account=${Uri.encodeComponent(sampleData.accountId)}';
        // The QR contains only the account id. Model the existing vault's
        // sealed K_v becoming available when unlock loads its secure secrets.
        fakeVault = _SyncKeyLoadingFakeVaultService();
        VaultService.instance = fakeVault;

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(home: LinkAccountScreen(enablePolling: false)),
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
      },
    );

    testWidgets(
      'Scanning encrypted recovery QR opens recovery decryption and restores credentials',
      (tester) async {
        final recoveryData = AccountRecoveryData(
          accountId: sampleData.accountId,
          identityPrivateKey: sampleData.identityPrivateKey,
          serverUrl: sampleData.serverUrl,
          vaultKey: SyncCrypto.base64UrlNoPad(List<int>.filled(32, 9)),
          createdAt: sampleData.createdAt,
        );
        late Uint8List recoveryBytes;
        await tester.runAsync(() async {
          recoveryBytes = await AccountRecoveryService.instance
              .exportEncryptedRecovery(
                masterPassword: testPassword,
                customData: recoveryData,
              );
        });
        final recoveryQr = AccountRecoveryService.toRecoveryQrUri(
          recoveryBytes,
        );
        expect(
          recoveryQr.length,
          lessThanOrEqualTo(AccountRecoveryService.maxRecoveryQrUriLength),
        );

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: LinkAccountScreen(
                initialScannedUri: recoveryQr,
                enablePolling: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Decrypt Recovery QR'), findsOneWidget);
        await tester.enterText(find.byType(TextField), testPassword);
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          await tester.tap(find.text('Decrypt & Restore'));
          await Future.delayed(const Duration(milliseconds: 750));
        });
        await tester.pumpAndSettle();

        expect(fakeVault.isUnlocked(), isTrue);
        expect(SettingsStore.syncAccountId, sampleData.accountId);
        expect(
          SettingsStore.syncVaultKey,
          SyncCrypto.base64UrlNoPad(List<int>.filled(32, 9)),
        );
        expect(SettingsStore.syncEnabled, isTrue);
      },
    );

    testWidgets(
      'Importing encrypted recovery file validates password and restores vault',
      (tester) async {
        // Generate encrypted recovery backup
        late Uint8List recoveryBytes;
        await tester.runAsync(() async {
          recoveryBytes = await AccountRecoveryService.instance
              .exportEncryptedRecovery(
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
          await Future.delayed(const Duration(milliseconds: 750));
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
          await Future.delayed(const Duration(milliseconds: 750));
        });
        await tester.pumpAndSettle();

        // Successfully decrypted & applied
        expect(fakeVault.isUnlocked(), isTrue);
        expect(SettingsStore.syncAccountId, sampleData.accountId);
        expect(
          SettingsStore.syncIdentityPrivateKey,
          sampleData.identityPrivateKey,
        );
        expect(SettingsStore.syncEnabled, isTrue);
      },
    );

    test('SyncCrypto SAS verification code matches protocol-v1 spec', () async {
      final code = SyncCrypto.computePairingVerificationCode(
        pairingId: '9a8b7c6d-5e4f-4321-9012-3456789abcde',
        accountId: SyncCrypto.decodeBase64Url(
          'qRQ3wxrmIQQXUtgz2a2Srf2EjJjRnXlohSIdQBRMSro',
        ),
        deviceId: '1f2e3d4c-5b6a-4978-8394-a5b6c7d8e9f0',
        deviceEd25519Pub: SyncCrypto.decodeBase64Url(
          'JUO5L_EJVRFHatyDadtt3JM2ZaEZeN2hQE7hBmypVZ0',
        ),
        deviceX25519Pub: SyncCrypto.decodeBase64Url(
          'Z13VdO13iTELPS52gfN5C0ZsdzsVIf7PNld5WDcepS8',
        ),
      );
      expect(code, '799256');
    });

    test('SyncCrypto direct X25519 pairing payload encrypt and decrypt roundtrip with AAD', () async {
      await SyncCrypto.instance.init();
      final targetXPub =
          await SyncCrypto.instance.deviceX25519PublicKeyBase64Url;
      const pairingId = '9a8b7c6d-5e4f-4321-9012-3456789abcde';
      final deviceId = SyncCrypto.instance.deviceId;

      final secret = SyncCrypto.newPairingSecret();
      final payload = {
        'account_id': sampleData.accountId,
        'key_version': 1,
        'wrap': 'test-wrap',
      };

      final encrypted = await SyncCrypto.encryptPairingPayloadWithPublicKey(
        remoteX25519PubB64u: targetXPub,
        payload: payload,
        pairingId: pairingId,
        deviceId: deviceId,
        pairingSecret: secret,
      );

      expect(encrypted, startsWith('x25519s.$pairingId.'));
      expect(encrypted.split('.').length, 6);

      final decrypted = await SyncCrypto.instance
          .decryptPairingPayloadWithPrivateKey(
            encryptedString: encrypted,
            deviceId: deviceId,
            pairingSecret: secret,
          );
      expect(decrypted['account_id'], sampleData.accountId);
      expect(decrypted['key_version'], 1);
      expect(decrypted['wrap'], 'test-wrap');
      expect(decrypted['pairing_id'], pairingId);
    });
  });
}
