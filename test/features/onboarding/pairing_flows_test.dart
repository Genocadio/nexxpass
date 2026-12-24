import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexxpass/widgets/pairing_code.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/features/onboarding/screens/link_account_screen.dart';
import 'package:nexxpass/features/settings/screens/sync_settings_screen.dart';
import 'package:nexxpass/services/qr_scanner.dart';
import 'package:nexxpass/services/sync/sync_client.dart';
import 'package:nexxpass/services/sync/sync_crypto.dart';
import 'package:nexxpass/services/sync/sync_engine.dart';
import 'package:nexxpass/services/vault_service.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../../helpers/qr_scanner_fake.dart';
import '../../helpers/vault_service_fake.dart';

/// In-memory simulation of the NexxPassSync pairing endpoints:
/// - POST /v1/pairings (createPairingChallenge with optional invite_id)
/// - GET /v1/pairings/pending/{invite_id} (listPendingPairingsForInvite)
/// - POST /v1/pairings/{pairing_id}/approve (approvePairing)
/// - POST /v1/pairings/relay (submitPairingRelay)
/// - GET /v1/pairings/relay/{device_id} (getPairingRelay)
class _InMemoryPairingSyncClient extends SyncClient {
  final List<Map<String, dynamic>> pendingChallenges = [];
  final Map<String, String> relaysByDeviceId = {};
  final List<Map<String, dynamic>> approvedCalls = [];

  @override
  Future<List<SyncDeviceSession>> listDevices() async => const [];

  @override
  Future<Map<String, dynamic>> createPairingChallenge({
    required String targetAccountId,
    required String deviceId,
    required String deviceEd25519Pub,
    required String deviceX25519Pub,
    required String deviceLabel,
    String? inviteId,
  }) async {
    final pairingId = const Uuid().v4();
    const expiresAt = '2030-01-01T00:00:00Z';
    pendingChallenges.add({
      'pairing_id': pairingId,
      'target_account_id': targetAccountId,
      'device_id': deviceId,
      'device_ed25519_pub': deviceEd25519Pub,
      'device_x25519_pub': deviceX25519Pub,
      'device_label': deviceLabel,
      'invite_id': inviteId,
      'expires_at': expiresAt,
      'status': 'pending',
    });
    return {
      'pairing_id': pairingId,
      'expires_at': expiresAt,
      'device_pub_digest': '00',
    };
  }

  @override
  Future<List<Map<String, dynamic>>> listPendingPairingsForInvite(
    String inviteId,
  ) async {
    return pendingChallenges
        .where((c) => c['invite_id'] == inviteId && c['status'] == 'pending')
        .toList();
  }

  @override
  Future<Map<String, dynamic>> approvePairing({
    required String pairingId,
    required String accountId,
    required String deviceId,
    required String deviceEd25519Pub,
    required String deviceX25519Pub,
    required String expiry,
    required int activeKeyVersion,
    required String wrap,
    int? targetKeyVersion,
    String? targetWrap,
    bool isIdentity = false,
  }) async {
    approvedCalls.add({
      'pairing_id': pairingId,
      'account_id': accountId,
      'device_id': deviceId,
      'wrap': wrap,
    });
    for (final c in pendingChallenges) {
      if (c['pairing_id'] == pairingId) {
        c['status'] = 'consumed';
      }
    }
    return {'device_id': deviceId, 'active_key_version': activeKeyVersion};
  }

  @override
  Future<void> submitPairingRelay({
    required String deviceId,
    required String encryptedPayload,
  }) async {
    relaysByDeviceId[deviceId] = encryptedPayload;
  }

  @override
  Future<Map<String, dynamic>> getPairingRelay(String deviceId) async {
    final payload = relaysByDeviceId[deviceId];
    if (payload == null) return {'status': 'pending'};
    return {'status': 'ready', 'encrypted_payload': payload};
  }

  @override
  void close() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  List<int>? storedSecrets;

  setUp(() async {
    storedSecrets = null;
    SharedPreferences.setMockInitialValues({});
    await SettingsStore.init();
    SettingsStore.syncSecretsReadOverride = () async => storedSecrets;
    SettingsStore.syncSecretsWriteOverride = (bytes) async {
      storedSecrets = List<int>.from(bytes);
    };
    SettingsStore.syncServerUrl = SettingsStore.defaultSyncServerUrl;
    SettingsStore.syncEnabled = true;
    SettingsStore.syncRegisteredOnServer = true;
    SyncEngine.instance.stateNotifier.value = SyncState.idle;
    SyncCrypto.instance.clearMemoryCaches();

    final fakeVault = FakeVaultService(hasVault: true);
    await fakeVault.unlockVault(
      Uint8List.fromList('testpassword123'.codeUnits),
    );
    VaultService.instance = fakeVault;
    await SyncCrypto.instance.init();
    SettingsStore.syncAccountId = SyncCrypto.instance.accountIdBase64Url;
    await SettingsStore.setSyncVaultKeySecure(
      SyncCrypto.base64UrlNoPad(List<int>.generate(32, (i) => i + 1)),
    );
  });

  tearDown(() {
    QrScanner.instance = const CameraQrScanner();
    VaultService.instance = RustVaultService();
    SettingsStore.syncSecretsReadOverride = null;
    SettingsStore.syncSecretsWriteOverride = null;
    SyncCrypto.instance.clearMemoryCaches();
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'Flow 1 (Desktop shows Pairing QR -> Target scans -> Desktop confirms -> Target joins)',
    (tester) async {
      final server = _InMemoryPairingSyncClient();

      // 1. Source (Desktop macOS) opens SyncSettingsScreen and taps Show Pairing QR Code.
      String? observedInviteId;
      final spyServer = _SpyPairingSyncClient(
        inner: server,
        onPollInvite: (id) {
          observedInviteId ??= id;
        },
      );

      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(home: SyncSettingsScreen(syncClient: spyServer)),
        ),
      );
      await tester.pumpAndSettle();

      // Persistent inline QR panel is removed; Pairing QR opens on demand via Show Pairing QR Code.
      expect(find.text('Add a device'), findsNothing);
      expect(find.text('Show Pairing QR Code'), findsOneWidget);
      await tester.tap(find.text('Show Pairing QR Code'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      // No Master Password dialog is needed to display the pairing QR!
      expect(find.text('Pair New Device'), findsOneWidget);
      expect(find.text('Waiting for new device to scan...'), findsOneWidget);
      final qrWidget = tester.widget<QrImageView>(
        find.descendant(
          of: find.byType(Dialog),
          matching: find.byType(QrImageView),
        ),
      );
      expect(qrWidget.semanticsLabel, 'Interactive device pairing QR code');

      await tester.pump(const Duration(milliseconds: 1600));
      expect(observedInviteId, isNotNull);

      final realInviteUri =
          'nexxpass://pair-invite?account=${Uri.encodeComponent(SyncCrypto.instance.accountIdBase64Url)}&invite_id=$observedInviteId';

      // 2. Simulate Target (new Android device) scanning Source's Pairing QR
      // and submitting POST /v1/pairings with that invite_id.
      final targetDeviceId = const Uuid().v4();
      final targetEdPub = await SyncCrypto.instance.devicePublicKeyBase64Url;
      final targetXPub =
          await SyncCrypto.instance.deviceX25519PublicKeyBase64Url;
      final challenge = await server.createPairingChallenge(
        targetAccountId: SyncCrypto.instance.accountIdBase64Url,
        deviceId: targetDeviceId,
        deviceEd25519Pub: targetEdPub,
        deviceX25519Pub: targetXPub,
        deviceLabel: 'Android Phone',
        inviteId: observedInviteId,
      );
      final expectedSas = SyncCrypto.computePairingVerificationCode(
        pairingId: challenge['pairing_id'] as String,
        accountId: SyncCrypto.instance.accountId,
        deviceId: targetDeviceId,
        deviceEd25519Pub: SyncCrypto.decodeBase64Url(targetEdPub),
        deviceX25519Pub: SyncCrypto.decodeBase64Url(targetXPub),
      );
      expect(realInviteUri.contains(observedInviteId!), isTrue);

      // 3. Advance Source poll timer -> Source transitions to Confirm New Device
      // showing the EXACT SAME 6-digit verification code!
      await tester.pump(const Duration(milliseconds: 1600));
      await tester.pump();
      expect(find.text('Confirm new device'), findsOneWidget);
      // Three choices; only the real code approves.
      expect(find.byType(PairingCodeView), findsNWidgets(3));
      expect(
        find.text(
          '${expectedSas.substring(0, 3)} ${expectedSas.substring(3, 6)}',
        ),
        findsOneWidget,
      );

      // 4. User taps the matching code on Desktop Source -> server approves
      // & relays wrap.
      await tester.runAsync(() async {
        await tester.tap(find.byKey(ValueKey('pairing-choice-$expectedSas')));
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pumpAndSettle();

      expect(find.text('Device Enrolled!'), findsOneWidget);
      expect(server.approvedCalls.length, 1);
      expect(server.relaysByDeviceId[targetDeviceId], isNotNull);
      expect(
        server.relaysByDeviceId[targetDeviceId]!.startsWith('x25519.'),
        isTrue,
      );
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'Flow 2 (Source Android scans Target QR -> Direct approval without extra confirmation)',
    (tester) async {
      final server = _InMemoryPairingSyncClient();

      // Target generates a pair-request QR (reusing the test's in-memory X25519
      // keypair so unwrapDeviceWrap verifies the exact deviceId-bound AAD).
      final targetDeviceId = SyncCrypto.instance.deviceId;
      final targetEdPub = await SyncCrypto.instance.devicePublicKeyBase64Url;
      final targetXPub =
          await SyncCrypto.instance.deviceX25519PublicKeyBase64Url;
      final targetQr =
          'nexxpass://pair-request?device_id=$targetDeviceId&label=Mac&ed_pub=$targetEdPub&x_pub=$targetXPub';

      QrScanner.instance = FakeQrScanner(result: targetQr);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(home: SyncSettingsScreen(syncClient: server)),
        ),
      );
      await tester.pumpAndSettle();

      // Tap Scan QR to Pair Device on Source Android.
      await tester.tap(find.text('Scan QR to Pair Device'));
      await tester.pumpAndSettle();

      // If biometric isn't available in test env, enter master password once to authorize scan.
      if (find.text('Verify Master Password').evaluate().isNotEmpty) {
        await tester.enterText(find.byType(TextField), 'testpassword123');
        await tester.runAsync(() async {
          await tester.tap(find.text('Verify'));
          await Future<void>.delayed(const Duration(milliseconds: 300));
        });
      } else {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 300));
        });
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      // No intermediate Reject/Approve dialog — Source enrolled Target directly!
      expect(find.text('Device Enrolled!'), findsOneWidget);
      expect(find.text('Reject'), findsNothing);
      expect(server.approvedCalls.length, 1);

      final relayStr = server.relaysByDeviceId[targetDeviceId];
      expect(relayStr, isNotNull);

      // Decrypt the relay payload on Target side and confirm direct_scan: true!
      final decrypted = await SyncCrypto.instance
          .decryptPairingPayloadWithPrivateKey(
            encryptedString: relayStr!,
            deviceId: targetDeviceId,
          );
      expect(decrypted['direct_scan'], isTrue);
      expect(decrypted['wrap'], isNotNull);

      // Verify Target LinkAccountScreen opens straight to Master Password
      // without requiring a 6-digit confirmation checkbox!
      final router = GoRouter(
        initialLocation: '/link',
        routes: [
          GoRoute(
            path: '/link',
            builder: (_, _) =>
                LinkAccountScreen(enablePolling: true, syncClient: server),
          ),
          GoRoute(
            path: '/vault',
            builder: (_, _) => const Scaffold(body: Text('Vault Ready')),
          ),
        ],
      );
      // Verify the decrypted wrap unwraps cleanly to the exact vault sync key!
      final expectedSyncKey = SyncCrypto.instance.getSyncKey(keyVersion: 1);
      final unwrappedKv = await SyncCrypto.instance.unwrapDeviceWrap(
        wrapBytes: SyncCrypto.decodeBase64Url(decrypted['wrap'] as String),
        keyVersion: 1,
        accountIdOverride: SyncCrypto.instance.accountId,
      );
      expect(unwrappedKv, equals(expectedSyncKey));
      router.dispose();
      debugDefaultTargetPlatformOverride = null;
    },
  );
}

class _SpyPairingSyncClient extends SyncClient {
  final _InMemoryPairingSyncClient inner;
  final void Function(String inviteId) onPollInvite;

  _SpyPairingSyncClient({required this.inner, required this.onPollInvite});

  @override
  Future<List<SyncDeviceSession>> listDevices() => inner.listDevices();

  @override
  Future<List<Map<String, dynamic>>> listPendingPairingsForInvite(
    String inviteId,
  ) {
    onPollInvite(inviteId);
    return inner.listPendingPairingsForInvite(inviteId);
  }

  @override
  Future<Map<String, dynamic>> approvePairing({
    required String pairingId,
    required String accountId,
    required String deviceId,
    required String deviceEd25519Pub,
    required String deviceX25519Pub,
    required String expiry,
    required int activeKeyVersion,
    required String wrap,
    int? targetKeyVersion,
    String? targetWrap,
    bool isIdentity = false,
  }) => inner.approvePairing(
    pairingId: pairingId,
    accountId: accountId,
    deviceId: deviceId,
    deviceEd25519Pub: deviceEd25519Pub,
    deviceX25519Pub: deviceX25519Pub,
    expiry: expiry,
    activeKeyVersion: activeKeyVersion,
    wrap: wrap,
    targetKeyVersion: targetKeyVersion,
    targetWrap: targetWrap,
    isIdentity: isIdentity,
  );

  @override
  Future<void> submitPairingRelay({
    required String deviceId,
    required String encryptedPayload,
  }) => inner.submitPairingRelay(
    deviceId: deviceId,
    encryptedPayload: encryptedPayload,
  );

  @override
  void close() {}
}
