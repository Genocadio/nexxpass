import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/features/onboarding/screens/link_account_screen.dart';
import 'package:nexxpass/features/settings/screens/sync_settings_screen.dart';
import 'package:nexxpass/features/settings/screens/sync_setup_wizard_screen.dart';
import 'package:nexxpass/features/vault/screens/record_edit_screen.dart';
import 'package:nexxpass/services/qr_scanner.dart';
import 'package:nexxpass/services/sync/sync_client.dart';
import 'package:nexxpass/services/sync/sync_engine.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/qr_scanner_fake.dart';
import '../../helpers/vault_service_fake.dart';

/// On macOS NexxPass only *shows* QR codes for another device to scan —
/// every camera-scan affordance is hidden, while the code displays stay.
///
/// The test binding reports Android, so the widget tests pin the macOS branch
/// through [TargetPlatformVariant], which sets and clears
/// [debugDefaultTargetPlatformOverride] inside the test body (the binding
/// verifies that foundation overrides are unset when the body ends).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final macOs = TargetPlatformVariant.only(TargetPlatform.macOS);

  late FakeQrScanner fakeQr;

  setUp(() async {
    fakeQr = FakeQrScanner(result: 'scanned');
    QrScanner.instance = fakeQr;

    SettingsStore.syncSecretsReadOverride = () async => null;
    SettingsStore.syncSecretsWriteOverride = (_) async {};
    SettingsStore.syncEnabled = false;
    SettingsStore.syncServerUrl = 'https://pass.nexxserve.dev';
    SettingsStore.syncLastSyncedAt = null;
    SyncEngine.instance.stateNotifier.value = SyncState.idle;

    final fakeVault = FakeVaultService(hasVault: true);
    await fakeVault.unlockVault(
      Uint8List.fromList('testpassword123'.codeUnits),
    );
    VaultService.instance = fakeVault;
  });

  tearDown(() {
    QrScanner.instance = const CameraQrScanner();
    VaultService.instance = RustVaultService();
    SettingsStore.syncSecretsReadOverride = null;
    SettingsStore.syncSecretsWriteOverride = null;
  });

  test('qrScanSupported follows the target platform', () {
    // The test binding reports Android, so scanning is on by default.
    expect(qrScanSupported, isTrue);

    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    expect(qrScanSupported, isFalse);

    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(qrScanSupported, isTrue);
    debugDefaultTargetPlatformOverride = null;
  });

  test(
    'CameraQrScanner fails closed on macOS instead of opening a camera',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      expect(await const CameraQrScanner().scan(_FakeBuildContext()), isNull);
      expect(
        await const CameraQrScanner().scanSync(_FakeBuildContext()),
        isNull,
      );
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'sync settings shows pairing QR & export recovery but hides scan & recovery QR rows',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: SyncSettingsScreen(syncClient: FakeSyncClient()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Show Pairing QR Code'), findsOneWidget);
      expect(find.text('Export Account Recovery'), findsOneWidget);
      expect(find.text('Show Recovery QR Code'), findsNothing);
      expect(find.text('Scan QR to Pair Device'), findsNothing);

      // Nothing tappable means no scan can be triggered.
      await tester.tap(find.text('Show Pairing QR Code'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(fakeQr.scanCount, 0);
    },
    variant: macOs,
  );

  testWidgets('sync setup wizard hides the scan row', (tester) async {
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: SyncSetupWizardScreen())),
    );
    await tester.pumpAndSettle();

    expect(find.text('Primary Device Setup'), findsOneWidget);
    expect(find.text('Scan QR Code to Pair'), findsNothing);
    expect(fakeQr.scanCount, 0);
  }, variant: macOs);

  testWidgets('link account keeps pairing code display, hides scan option', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 2400);
    addTearDown(() => tester.view.resetPhysicalSize());

    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(home: LinkAccountScreen(enablePolling: false)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Import Recovery File'), findsOneWidget);
    expect(find.text('Scan QR Code'), findsNothing);
    expect(fakeQr.scanCount, 0);
  }, variant: macOs);

  testWidgets(
    'record editor hides every scan affordance and never auto-scans',
    (tester) async {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: RecordEditScreen(uuid: null, initialKind: 'authenticator'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // No auto-open on a new authenticator, and no scan buttons anywhere.
      expect(fakeQr.scanCount, 0);
      expect(find.byTooltip('Scan QR code'), findsNothing);
      expect(find.byTooltip('Scan Wi-Fi QR code'), findsNothing);
      expect(find.text('Scan QR code'), findsNothing);

      // Helper text no longer promises a scanner.
      expect(find.textContaining('scan a QR code'), findsNothing);

      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
    variant: macOs,
  );
}

/// Keeps [SyncSettingsScreen] off the network in these tests.
class FakeSyncClient extends SyncClient {
  @override
  Future<List<SyncDeviceSession>> listDevices() async => [];

  @override
  void close() {}
}

/// Minimal context for exercising the scanner's fail-closed guard without a
/// widget tree — on macOS no navigation happens, so it is never dereferenced.
class _FakeBuildContext implements BuildContext {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}
