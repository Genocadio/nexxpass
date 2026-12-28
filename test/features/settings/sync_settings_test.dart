import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nexxpass/features/settings/screens/settings_screen.dart';
import 'package:nexxpass/services/qr_scanner.dart';
import 'package:nexxpass/services/sync/sync_client.dart';
import 'package:nexxpass/services/sync/sync_engine.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/qr_scanner_fake.dart';
import '../../helpers/vault_service_fake.dart';

import 'package:nexxpass/core/utils/platform_ui.dart';
import 'package:nexxpass/widgets/app_switch.dart';

class FakeSyncClient extends SyncClient {
  List<SyncDeviceSession> devices = [];
  final List<String> revokedDeviceIds = [];

  @override
  Future<List<SyncDeviceSession>> listDevices() async {
    return List.from(devices);
  }

  @override
  Future<Map<String, dynamic>> revokeDevice(String deviceId) async {
    revokedDeviceIds.add(deviceId);
    devices.removeWhere((d) => d.deviceId == deviceId);
    final remaining = devices.where((d) => !d.isRevoked).length;
    return {
      'device_id': deviceId,
      'active_key_version': 1,
      'was_last_device': remaining == 0,
      'remaining_active_devices': remaining,
      'account_status': remaining == 0 ? 'deletion_pending' : 'active',
      'deletion_grace_days': 10,
    };
  }

  @override
  void close() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeQrScanner fakeQr;
  Uint8List? persistedSyncSecrets;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    persistedSyncSecrets = null;
    SettingsStore.syncSecretsReadOverride = () async => persistedSyncSecrets;
    SettingsStore.syncSecretsWriteOverride = (bytes) async {
      persistedSyncSecrets = Uint8List.fromList(bytes);
    };
    fakeQr = FakeQrScanner();
    QrScanner.instance = fakeQr;
    final fakeVault = FakeVaultService(
      hasVault: true,
      unlockPassword: 'testpassword123',
    );
    await fakeVault.unlockVault(
      Uint8List.fromList('testpassword123'.codeUnits),
    );
    VaultService.instance = fakeVault;
    SettingsStore.syncEnabled = false;
    SettingsStore.syncServerUrl = 'https://pass.nexxserve.dev';
    SettingsStore.syncLastSyncedAt = null;
    SyncEngine.instance.stateNotifier.value = SyncState.idle;
  });

  tearDown(() {
    SettingsStore.syncSecretsReadOverride = null;
    SettingsStore.syncSecretsWriteOverride = null;
    QrScanner.instance = const CameraQrScanner();
  });

  group('Backup & Cloud Sync Settings', () {
    test('Default mode is local only (sync disabled)', () {
      expect(SettingsStore.syncEnabled, isFalse);
      expect(SettingsStore.syncServerUrl, 'https://pass.nexxserve.dev');
    });

    testWidgets(
      'SettingsScreen displays Backup & Sync card with local only subtitle when disabled',
      (tester) async {
        await tester.pumpWidget(
          const ProviderScope(child: MaterialApp(home: SettingsScreen())),
        );
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          find.text('BACKUP & CLOUD SYNC'),
          100.0,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();

        expect(find.text('BACKUP & CLOUD SYNC'), findsOneWidget);
        expect(find.text('Backup & Sync'), findsOneWidget);
        expect(find.text('Local only'), findsOneWidget);
        expect(find.text('Sync Settings'), findsNothing);
      },
    );

    testWidgets(
      'SettingsScreen hides toggle and shows Sync Settings tile when sync is enabled',
      (tester) async {
        SettingsStore.syncEnabled = true;

        await tester.pumpWidget(
          const ProviderScope(child: MaterialApp(home: SettingsScreen())),
        );
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          find.text('BACKUP & CLOUD SYNC'),
          100.0,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();

        // Outer switch is gone
        expect(find.byType(AppSwitch), findsNothing);
        // Clean Sync Settings entry is shown
        expect(find.text('Sync Settings'), findsOneWidget);
        expect(find.text('Active • End-to-End Encrypted'), findsOneWidget);
      },
    );

    testWidgets(
      'SyncSetupWizardScreen renders clean layout without test server controls',
      (tester) async {
        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(home: SyncSetupWizardScreen()),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Set Up Backup & Sync'), findsOneWidget);
        expect(find.text('SERVER ENDPOINT'), findsNothing);
        expect(find.byType(TextField), findsNothing);
        expect(find.text('Test Connection'), findsNothing);
        expect(find.text('NEW SYNC SETUP'), findsOneWidget);
        expect(find.text('Primary Device Setup'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.text('Enable Backup & Sync'),
          100.0,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();

        expect(find.text('Enable Backup & Sync'), findsOneWidget);
        expect(find.text('Cancel (Keep Local Only)'), findsOneWidget);
      },
    );

    testWidgets('Enabling sync in wizard persists state and returns true', (
      tester,
    ) async {
      bool? result;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  result = await Navigator.of(context).push<bool>(
                    MaterialPageRoute(
                      builder: (_) => const SyncSetupWizardScreen(),
                    ),
                  );
                },
                child: const Text('Open Wizard'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Open Wizard'));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Enable Backup & Sync'),
        100.0,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      expect(find.text('Enable Backup & Sync'), findsOneWidget);
      await tester.tap(find.text('Enable Backup & Sync'));
      // Enabling does real async work (device keys, a first sync against
      // the test binding's stub HTTP client, which answers 400): let it run
      // on the real clock until the next steps show.
      final nextSteps = find.text('Sync is on');
      for (var i = 0; i < 100 && nextSteps.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
      expect(SettingsStore.syncEnabled, isTrue);

      // Sync is on: a recovery file and another device are offered next.
      expect(nextSteps, findsOneWidget);
      expect(find.byKey(const Key('sync_next_recovery')), findsOneWidget);
      expect(find.byKey(const Key('sync_next_add_device')), findsOneWidget);
      await tester.tap(find.byKey(const Key('sync_next_done')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(result, isTrue);
    });

    testWidgets(
      'SyncSettingsScreen exposes pairing, sync actions and turn-off toggle',
      (tester) async {
        SettingsStore.syncEnabled = true;
        // Pairing actions call _ensureSyncReadyForPairing(), which triggers
        // SyncEngine registration when the account is not yet registered.
        // That background loop against the real server prevents pumpAndSettle
        // from settling. Model an already-registered account instead.
        SettingsStore.syncRegisteredOnServer = true;
        SettingsStore.syncAccountId = 'dGVzdC1hY2NvdW50LWlk';
        SettingsStore.syncVaultKey = 'test-vault-key';
        final fakeClient = FakeSyncClient();

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: SyncSettingsScreen(syncClient: fakeClient),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Sync Settings'), findsOneWidget);
        expect(find.text('SERVER CONNECTION'), findsNothing);
        expect(find.text('ACTIONS & PAIRING'), findsOneWidget);
        expect(find.text('Sync Now'), findsOneWidget);
        expect(find.text('Not synced yet'), findsOneWidget);
        expect(find.text('Scan QR to Pair Device'), findsOneWidget);
        expect(find.text('Show Pairing QR Code'), findsOneWidget);
        expect(find.text('Export Account Recovery'), findsOneWidget);
        expect(find.text('CONNECTED DEVICES & SESSIONS'), findsOneWidget);
        expect(
          find.text(isMacOSUi ? 'This Mac' : 'This Device'),
          findsOneWidget,
        );
        expect(find.text('Current'), findsOneWidget);

        // 1. Test Scan QR (requires auth)
        await tester.tap(find.text('Scan QR to Pair Device'));
        await tester.pumpAndSettle();
        expect(find.text('Verify Master Password'), findsOneWidget);
        await tester.enterText(find.byType(TextField).last, 'testpassword123');
        await tester.tap(find.text('Verify'));
        await tester.pumpAndSettle();
        expect(fakeQr.scanCount, 1);

        // 2. The pairing QR waits for a new device to scan it. It polls
        // until then, so pump frames rather than waiting to settle.
        await tester.tap(find.text('Show Pairing QR Code'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Pair New Device'), findsOneWidget);
        expect(find.text('Waiting for new device to scan...'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text('Pair New Device'), findsNothing);

        // 3. Test Turn Off Sync
        await tester.scrollUntilVisible(
          find.text('Turn Off Sync'),
          50.0,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();

        expect(find.text('Turn Off Sync'), findsOneWidget);
        await tester.tap(find.text('Turn Off Sync'));
        await tester.pumpAndSettle();
        expect(find.text('Stop syncing on this device?'), findsOneWidget);
        await tester.tap(find.byKey(const Key('leave_sync_keep')));
        await tester.pumpAndSettle();
        expect(SettingsStore.syncEnabled, isFalse);
      },
    );

    testWidgets(
      'the recovery file row warns until a file is saved, then dates it',
      (tester) async {
        SettingsStore.syncEnabled = true;
        SettingsStore.syncRegisteredOnServer = true;
        SettingsStore.syncAccountId = 'dGVzdC1hY2NvdW50LWlk';
        SettingsStore.syncVaultKey = 'test-vault-key';
        SettingsStore.recoveryFileSavedAt = null;

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: SyncSettingsScreen(syncClient: FakeSyncClient()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('Not saved yet'), findsOneWidget);

        SettingsStore.recoveryFileSavedAt = DateTime(2026, 12, 1);
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              key: UniqueKey(),
              home: SyncSettingsScreen(syncClient: FakeSyncClient()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('Not saved yet'), findsNothing);
        expect(find.textContaining('Saved Dec 1, 2026'), findsOneWidget);
        SettingsStore.recoveryFileSavedAt = null;
      },
    );

    testWidgets('openAddDevice opens the pairing code at once', (tester) async {
      SettingsStore.syncEnabled = true;
      SettingsStore.syncRegisteredOnServer = true;
      SettingsStore.syncAccountId = 'dGVzdC1hY2NvdW50LWlk';
      SettingsStore.syncVaultKey = 'test-vault-key';

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: SyncSettingsScreen(
              syncClient: FakeSyncClient(),
              openAddDevice: true,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Pair New Device'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    });

    test('a new sync key forgets the saved recovery file', () async {
      SettingsStore.syncSecretsReadOverride = () async => null;
      SettingsStore.syncSecretsWriteOverride = (_) async {};
      addTearDown(() {
        SettingsStore.syncSecretsReadOverride = null;
        SettingsStore.syncSecretsWriteOverride = null;
      });
      await SettingsStore.setSyncVaultKeySecure('key-one');
      SettingsStore.recoveryFileSavedAt = DateTime(2026, 12, 1);

      await SettingsStore.setSyncVaultKeySecure('key-one');
      expect(SettingsStore.recoveryFileSavedAt, isNotNull, reason: 'same key');

      await SettingsStore.setSyncVaultKeySecure('key-two');
      expect(SettingsStore.recoveryFileSavedAt, isNull);
    });

    test(
      'a rotated or paired keyring forgets the saved recovery file',
      () async {
        SettingsStore.syncSecretsReadOverride = () async => null;
        SettingsStore.syncSecretsWriteOverride = (_) async {};
        addTearDown(() {
          SettingsStore.syncSecretsReadOverride = null;
          SettingsStore.syncSecretsWriteOverride = null;
        });
        await SettingsStore.setSyncKeyring(
          activeKey: 'key-one',
          activeVersion: 1,
        );
        SettingsStore.recoveryFileSavedAt = DateTime(2026, 12, 1);

        // A pending rotation key alone leaves the active key, and the file.
        await SettingsStore.setSyncKeyring(
          activeKey: 'key-one',
          activeVersion: 1,
          pendingKey: 'key-two',
          pendingVersion: 2,
        );
        expect(SettingsStore.recoveryFileSavedAt, isNotNull);

        await SettingsStore.setSyncKeyring(
          activeKey: 'key-two',
          activeVersion: 2,
        );
        expect(SettingsStore.recoveryFileSavedAt, isNull);
      },
    );

    test('a keyring that fails to save keeps the recovery date', () async {
      SettingsStore.syncSecretsReadOverride = () async => null;
      SettingsStore.syncSecretsWriteOverride = (_) async {};
      addTearDown(() {
        SettingsStore.syncSecretsReadOverride = null;
        SettingsStore.syncSecretsWriteOverride = null;
      });
      await SettingsStore.setSyncKeyring(
        activeKey: 'key-one',
        activeVersion: 1,
      );
      SettingsStore.recoveryFileSavedAt = DateTime(2026, 12, 1);
      SettingsStore.syncSecretsWriteOverride = (_) async =>
          throw StateError('disk full');

      final ok = await SettingsStore.setSyncKeyring(
        activeKey: 'key-two',
        activeVersion: 2,
      );
      expect(ok, isFalse);
      expect(SettingsStore.recoveryFileSavedAt, isNotNull);
    });

    testWidgets(
      'SyncSettingsScreen renders device sessions and allows revoking remote device',
      (tester) async {
        SettingsStore.syncEnabled = true;
        SettingsStore.syncDeviceId = 'device-current';

        final fakeClient = FakeSyncClient()
          ..devices = [
            SyncDeviceSession(
              deviceId: 'device-current',
              deviceLabel: 'Galaxy S24 Ultra',
              lastSeenAt: '2026-10-26T20:00:00Z',
              createdAt: '2026-10-20T10:00:00Z',
              lastSeenSeq: 12,
              accountHighWatermark: 12,
              firstSyncAt: '2026-10-20T10:05:00Z',
              revokedAt: null,
            ),
            SyncDeviceSession(
              deviceId: 'device-macbook',
              deviceLabel: 'MacBook Pro',
              lastSeenAt: '2026-10-26T18:00:00Z',
              createdAt: '2026-10-21T10:00:00Z',
              lastSeenSeq: 10,
              accountHighWatermark: 12,
              firstSyncAt: '2026-10-21T10:05:00Z',
              revokedAt: null,
            ),
          ];

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: SyncSettingsScreen(syncClient: fakeClient),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Current device check
        expect(find.text('Galaxy S24 Ultra (This device)'), findsOneWidget);
        expect(find.text('Up to date'), findsOneWidget);
        expect(find.textContaining('Last synced'), findsNWidgets(2));

        // Remote active device check
        expect(find.text('MacBook Pro'), findsOneWidget);
        expect(find.text('Behind'), findsOneWidget);
        expect(find.textContaining('Seq:'), findsNothing);
        expect(find.byIcon(Icons.remove_circle_outline), findsOneWidget);

        // Tap revoke on MacBook Pro
        await tester.scrollUntilVisible(
          find.byIcon(Icons.remove_circle_outline),
          50.0,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byIcon(Icons.remove_circle_outline));
        await tester.pumpAndSettle();

        // Confirmation dialog opens
        expect(find.text('Revoke Device Session?'), findsOneWidget);
        expect(
          find.textContaining(
            'Are you sure you want to disconnect "MacBook Pro"?',
          ),
          findsOneWidget,
        );

        // Confirm revoke
        await tester.tap(find.widgetWithText(FilledButton, 'Revoke'));
        await tester.pumpAndSettle();

        // Verify fake client was called
        expect(fakeClient.revokedDeviceIds, contains('device-macbook'));
        expect(find.text('Session "MacBook Pro" revoked.'), findsOneWidget);
        expect(find.text('MacBook Pro'), findsNothing);
      },
    );

    test(
      'handleDeviceRevoked wipes sync keys and disables sync on revocation',
      () async {
        expect(
          SyncEngine.isDeviceRevokedOrUnauthorized(
            Exception('HttpException: 403 device_revoked'),
          ),
          isTrue,
        );
        expect(
          SyncEngine.isDeviceRevokedOrUnauthorized(
            Exception('HttpException: 403 sync_disabled'),
          ),
          isTrue,
        );
        // Generic 401 or invalid_signature must NOT trigger destructive revocation
        expect(
          SyncEngine.isDeviceRevokedOrUnauthorized(
            Exception('HttpException: HTTP 401 Unauthorized'),
          ),
          isFalse,
        );
        expect(
          SyncEngine.isDeviceRevokedOrUnauthorized(
            Exception('HttpException: 401 invalid_signature'),
          ),
          isFalse,
        );

        SettingsStore.syncEnabled = true;
        SettingsStore.syncRegisteredOnServer = true;
        SettingsStore.syncDeviceId = 'device-revoked-1';
        await SettingsStore.setSyncDevicePrivateKeySecure('dev-priv-key');
        await SettingsStore.setSyncVaultKeySecure('master-vault-key-kv');
        await SettingsStore.setSyncIdentityPrivateKeySecure(
          'identity-priv-key',
        );

        await SyncEngine.instance.handleDeviceRevoked(wipeLocalVault: false);

        expect(SettingsStore.syncEnabled, isFalse);
        expect(SettingsStore.syncRegisteredOnServer, isFalse);
        expect(SettingsStore.syncDeviceId, isEmpty);
        await SettingsStore.loadSecureKeys();
        expect(SettingsStore.syncDevicePrivateKey, isEmpty);
        expect(SettingsStore.syncVaultKey, isEmpty);
        expect(SettingsStore.syncIdentityPrivateKey, isEmpty);
      },
    );

    test(
      'a revocation reported by the server never wipes the local vault',
      () async {
        final fake = VaultService.instance as FakeVaultService;
        fake.wipeCount = 0;
        SyncEngine.instance.localVaultWipedNotifier.value = false;
        SettingsStore.syncEnabled = true;

        // The path every server `device_revoked` answer takes.
        await SyncEngine.instance.handleDeviceRevoked();

        expect(SettingsStore.syncEnabled, isFalse);
        expect(fake.wipeCount, 0);
        expect(SyncEngine.instance.localVaultWipedNotifier.value, isFalse);

        // Only the user's own "remove this device" asks for the wipe.
        await SyncEngine.instance.handleDeviceRevoked(wipeLocalVault: true);
        expect(fake.wipeCount, 1);
        SyncEngine.instance.localVaultWipedNotifier.value = false;
      },
    );
  });
}
