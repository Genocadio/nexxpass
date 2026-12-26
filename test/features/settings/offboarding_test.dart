import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:flutter/services.dart';
import 'package:nexxpass/features/settings/screens/about_settings_screen.dart';
import 'package:nexxpass/features/settings/screens/security_settings_screen.dart';
import 'package:nexxpass/features/settings/screens/sync_settings_screen.dart';
import 'package:nexxpass/services/offboarding_service.dart';
import 'package:nexxpass/services/sync/sync_client.dart';
import 'package:nexxpass/services/sync/sync_engine.dart';
import 'package:nexxpass/services/sync/sync_outbox.dart';
import 'package:nexxpass/services/vault_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/vault_service_fake.dart';

/// A server with a list of devices; revoking one removes it.
class _Server extends SyncClient {
  _Server(this.devices);
  List<SyncDeviceSession> devices;
  final List<String> revoked = [];

  @override
  Future<List<SyncDeviceSession>> listDevices() async => List.of(devices);

  @override
  Future<Map<String, dynamic>> revokeDevice(String deviceId) async {
    revoked.add(deviceId);
    devices.removeWhere((d) => d.deviceId == deviceId);
    return {
      'device_id': deviceId,
      'was_last_device': devices.isEmpty,
      'deletion_grace_days': 10,
    };
  }

  @override
  void close() {}
}

SyncDeviceSession _device(String id, String label) => SyncDeviceSession(
  deviceId: id,
  deviceLabel: label,
  createdAt: '2026-01-01T10:00:00Z',
  lastSeenAt: '2026-01-02T10:00:00Z',
  lastSeenSeq: 1,
);

const _password = 'testpassword123';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeVaultService vault;
  Uint8List? secrets;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    secrets = null;
    SettingsStore.syncSecretsReadOverride = () async => secrets;
    SettingsStore.syncSecretsWriteOverride = (bytes) async {
      secrets = Uint8List.fromList(bytes);
    };
    vault = FakeVaultService(hasVault: true, unlockPassword: _password);
    await vault.unlockVault(Uint8List.fromList(_password.codeUnits));
    VaultService.instance = vault;
    await SyncOutbox.instance.clear();
    SettingsStore.syncEnabled = true;
    SettingsStore.syncRegisteredOnServer = true;
    SettingsStore.syncServerUrl = 'https://pass.nexxserve.dev';
    SettingsStore.syncDeviceId = 'this-device';
    SettingsStore.syncAccountId = 'dGVzdC1hY2NvdW50LWlk';
    SettingsStore.syncVaultKey = 'test-vault-key';
    SyncEngine.instance.stateNotifier.value = SyncState.idle;
    SyncEngine.instance.localVaultWipedNotifier.value = false;
  });

  tearDown(() {
    SettingsStore.syncSecretsReadOverride = null;
    SettingsStore.syncSecretsWriteOverride = null;
    SettingsStore.syncEnabled = false;
    SyncEngine.instance.localVaultWipedNotifier.value = false;
  });

  group('OffboardingService', () {
    test(
      'keeping the vault while others sync removes every sync key',
      () async {
        final server = _Server([
          _device('this-device', 'This Mac'),
          _device('phone', 'Phone'),
        ]);
        final result = await OffboardingService.instance.leaveSync(
          client: server,
          erase: false,
        );
        expect(result.outcome, LeaveSyncOutcome.leftKept);
        expect(server.revoked, ['this-device']);
        expect(SettingsStore.syncEnabled, isFalse);
        expect(SettingsStore.syncAccountId, isEmpty);
        expect(SettingsStore.syncVaultKey, isEmpty);
        expect(vault.wipeCount, 0, reason: 'the vault stays');
        expect(SyncEngine.instance.stateNotifier.value, SyncState.idle);
      },
    );

    test('the last device keeps its account for the recovery window', () async {
      final server = _Server([_device('this-device', 'This Mac')]);
      final result = await OffboardingService.instance.leaveSync(
        client: server,
        erase: false,
      );
      expect(result.outcome, LeaveSyncOutcome.lastDeviceKept);
      expect(result.graceDays, 10);
      expect(SettingsStore.syncEnabled, isFalse);
      expect(vault.wipeCount, 0);
    });

    test('erasing leaves sync and wipes the vault', () async {
      final server = _Server([
        _device('this-device', 'This Mac'),
        _device('phone', 'Phone'),
      ]);
      final result = await OffboardingService.instance.leaveSync(
        client: server,
        erase: true,
      );
      expect(result.outcome, LeaveSyncOutcome.erased);
      expect(server.revoked, ['this-device']);
      expect(vault.wipeCount, 1);
      expect(SyncEngine.instance.localVaultWipedNotifier.value, isTrue);
    });

    test(
      'erasing a vault that never synced asks nothing of the server',
      () async {
        SettingsStore.syncEnabled = false;
        final server = _Server([]);
        await OffboardingService.instance.eraseThisDevice(client: server);
        expect(server.revoked, isEmpty);
        expect(vault.wipeCount, 1);
        expect(SyncEngine.instance.localVaultWipedNotifier.value, isTrue);
      },
    );

    test('pending changes count only while sync is on', () async {
      await SyncOutbox.instance.enqueue(
        op: 'put',
        itemId: 'item-1',
        baseVersion: 1,
        blob: 'blob',
      );
      expect(await OffboardingService.instance.pendingChanges(), 1);
      SettingsStore.syncEnabled = false;
      expect(await OffboardingService.instance.pendingChanges(), 0);
    });
  });

  group('Leaving sync in Sync settings', () {
    Future<_Server> open(WidgetTester tester, {int others = 1}) async {
      final server = _Server([
        _device('this-device', 'This Mac'),
        for (var i = 0; i < others; i++) _device('other-$i', 'Phone $i'),
      ]);
      tester.view.physicalSize = const Size(1000, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(home: SyncSettingsScreen(syncClient: server)),
        ),
      );
      await tester.pumpAndSettle();
      return server;
    }

    Future<void> tapTurnOff(WidgetTester tester) async {
      await tester.scrollUntilVisible(
        find.text('Turn Off Sync'),
        80,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Turn Off Sync'));
      await tester.pumpAndSettle();
    }

    testWidgets('offers keeping the vault first and keeps it', (tester) async {
      final server = await open(tester);
      await tapTurnOff(tester);
      expect(find.text('Stop syncing on this device?'), findsOneWidget);
      expect(find.textContaining('1 other device keeps syncing'), findsOne);
      final keep = tester.getTopLeft(find.byKey(const Key('leave_sync_keep')));
      final erase = tester.getTopLeft(
        find.byKey(const Key('leave_sync_erase')),
      );
      expect(keep.dy, lessThan(erase.dy), reason: 'the safe choice is first');

      await tester.tap(find.byKey(const Key('leave_sync_keep')));
      await tester.pumpAndSettle();
      expect(server.revoked, ['this-device']);
      expect(SettingsStore.syncEnabled, isFalse);
      expect(vault.wipeCount, 0);
    });

    testWidgets('erasing needs the master password', (tester) async {
      final server = await open(tester);
      await tapTurnOff(tester);
      await tester.tap(find.byKey(const Key('leave_sync_erase')));
      await tester.pumpAndSettle();
      expect(find.text('Erase the vault on this device?'), findsOneWidget);
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text('Confirm Master Password'), findsOneWidget);

      await tester.enterText(find.byType(TextField).last, 'wrong-password');
      await tester.tap(find.text('Erase'));
      await tester.pumpAndSettle();
      expect(find.text('Confirm Master Password'), findsOneWidget);
      expect(vault.wipeCount, 0, reason: 'a wrong password erases nothing');

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(server.revoked, isEmpty);
      expect(SettingsStore.syncEnabled, isTrue);

      await tapTurnOff(tester);
      await tester.tap(find.byKey(const Key('leave_sync_erase')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, _password);
      await tester.tap(find.text('Erase'));
      await tester.pumpAndSettle();
      expect(server.revoked, ['this-device']);
      expect(vault.wipeCount, 1);
    });

    testWidgets('warns about changes not synced yet', (tester) async {
      await SyncOutbox.instance.enqueue(
        op: 'put',
        itemId: 'item-1',
        baseVersion: 1,
        blob: 'blob',
      );
      final server = await open(tester);
      await tapTurnOff(tester);
      await tester.tap(find.byKey(const Key('leave_sync_keep')));
      await tester.pumpAndSettle();
      expect(find.text('1 change hasn’t synced'), findsOneWidget);
      expect(find.text('Sync now'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(server.revoked, isEmpty, reason: 'cancelled: still syncing');
      expect(SettingsStore.syncEnabled, isTrue);
    });
  });

  group('Erasing from Security', () {
    testWidgets('asks for a backup choice and the master password', (
      tester,
    ) async {
      SettingsStore.syncEnabled = false;
      tester.view.physicalSize = const Size(1000, 3000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: Scaffold(body: SecuritySettingsScreen(showAppBar: false)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final erase = find.byKey(const Key('security_erase_vault'));
      await tester.scrollUntilVisible(
        erase,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(erase);
      await tester.pumpAndSettle();
      expect(find.text('Erase the vault on this device?'), findsOneWidget);
      expect(find.text('Export backup…'), findsOneWidget);
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, _password);
      await tester.tap(find.text('Erase'));
      await tester.pumpAndSettle();
      expect(vault.wipeCount, 1);
      expect(SyncEngine.instance.localVaultWipedNotifier.value, isTrue);
    });
  });

  group('Uninstalling on macOS', () {
    final cleanups = <Map<Object?, Object?>>[];
    const channel = MethodChannel('com.nexxserve.nexxpass/platform');

    setUp(() {
      cleanups.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'performUninstallCleanup') {
              cleanups.add(call.arguments as Map<Object?, Object?>);
            }
            return null;
          });
    });
    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    Future<void> openUninstall(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1000, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: Scaffold(body: AboutSettingsScreen(showAppBar: false)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('about_uninstall')));
      await tester.pumpAndSettle();
    }

    testWidgets('keeping the vault is first; deleting it needs the password', (
      tester,
    ) async {
      SettingsStore.syncEnabled = false;
      await openUninstall(tester);
      final keep = tester.getTopLeft(
        find.byKey(const Key('uninstall_keep_data')),
      );
      final delete = tester.getTopLeft(
        find.byKey(const Key('uninstall_delete_everything')),
      );
      expect(keep.dy, lessThan(delete.dy));

      await tester.tap(find.byKey(const Key('uninstall_delete_everything')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text('Confirm Master Password'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(cleanups, isEmpty, reason: 'cancelled: nothing removed');

      await tester.tap(find.byKey(const Key('about_uninstall')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('uninstall_delete_everything')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, _password);
      await tester.tap(find.text('Erase'));
      await tester.pumpAndSettle();
      expect(cleanups, hasLength(1));
      expect(cleanups.single['deleteVaultData'], isTrue);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('a synced Mac signs out of sync before deleting everything', (
      tester,
    ) async {
      final server = _Server([
        _device('this-device', 'This Mac'),
        _device('phone', 'Phone'),
      ]);
      OffboardingService.clientFactoryForTesting = () => server;
      addTearDown(() => OffboardingService.clientFactoryForTesting = null);
      await openUninstall(tester);
      await tester.tap(find.byKey(const Key('uninstall_delete_everything')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, _password);
      await tester.tap(find.text('Erase'));
      await tester.pumpAndSettle();
      expect(server.revoked, ['this-device']);
      expect(cleanups.single['deleteVaultData'], isTrue);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  });
}
