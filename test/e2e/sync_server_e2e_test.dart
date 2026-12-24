// End-to-end check of the sync client against a real NexxPass Sync server:
// signed requests, the offline lease and clock correction, the live event
// stream, and a full key rotation (start, sweep, complete, promote).
//
// Skipped unless NEXXPASS_E2E_SERVER points at a running server, e.g.
//   NEXXPASS_E2E_SERVER=http://127.0.0.1:18787 flutter test test/e2e/
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/services/sync/sync_client.dart';
import 'package:nexxpass/services/sync/sync_crypto.dart';
import 'package:nexxpass/services/sync/sync_live_events.dart';
import 'package:nexxpass/services/sync/sync_protocol_error.dart';
import 'package:nexxpass/services/sync/sync_rotation.dart';
import 'package:nexxpass/services/vault_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../helpers/vault_service_fake.dart';

void main() {
  final server = Platform.environment['NEXXPASS_E2E_SERVER'];
  TestWidgetsFlutterBinding.ensureInitialized();
  List<int>? storedSecrets;

  setUpAll(() => HttpOverrides.global = null);

  setUp(() async {
    storedSecrets = null;
    SharedPreferences.setMockInitialValues({});
    await SettingsStore.init();
    SettingsStore.syncSecretsReadOverride = () async => storedSecrets;
    SettingsStore.syncSecretsWriteOverride = (bytes) async {
      storedSecrets = List<int>.from(bytes);
    };
    SyncCrypto.instance.clearMemoryCaches();
    final vault = FakeVaultService(hasVault: true);
    await vault.unlockVault(Utf8Encoder().convert('testpassword123'));
    VaultService.instance = vault;
    SettingsStore.syncServerUrl = server ?? '';
    await SyncCrypto.instance.init();
    SettingsStore.syncAccountId = SyncCrypto.instance.accountIdBase64Url;
    await SettingsStore.setSyncKeyring(
      activeKey: SyncCrypto.base64UrlNoPad(SyncCrypto.generateSyncKey()),
      activeVersion: 1,
    );
  });

  tearDown(() {
    SettingsStore.syncSecretsReadOverride = null;
    SettingsStore.syncSecretsWriteOverride = null;
    SyncCrypto.instance.clearMemoryCaches();
  });

  Future<SyncMutation> put(String itemId, int baseVersion) async {
    final keyVersion = SyncCrypto.writeKeyVersion;
    return SyncMutation(
      op: 'put',
      operationId: const Uuid().v4(),
      itemId: itemId,
      baseVersion: baseVersion,
      keyVersion: keyVersion,
      blob: await SyncCrypto.instance.encryptItemBlob(
        jsonBytes: utf8.encode('{"title":"e2e $baseVersion"}'),
        itemId: itemId,
        newItemVersion: baseVersion + 1,
        keyVersion: keyVersion,
      ),
    );
  }

  test(
    'signed requests, lease, live events and a full key rotation',
    () async {
      final client = SyncClient();
      await client.registerAccount(deviceLabel: 'e2e device');

      // Lease and server time come back on signed answers.
      final me = await client.getAccountMe();
      expect(me['active_key_version'], 1);
      expect(me['next_key_version'], 2);
      expect(SettingsStore.syncLeaseExpiresAt, isNotNull);
      expect(SettingsStore.syncClockOffsetSeconds, 0);

      // A wrong learned clock offset: the request is refused, the Date header
      // corrects it, and the next request goes through.
      SettingsStore.syncClockOffsetSeconds = -1000;
      await expectLater(client.getAccountMe(), throwsA(isA<HttpException>()));
      expect(SettingsStore.syncClockOffsetSeconds, 0);
      expect((await client.getAccountMe())['active_key_version'], 1);

      // Live events: a commit is announced on the stream.
      final changed = Completer<int?>();
      final live = SyncLiveEvents(
        open: client.openSyncEvents,
        onEvent: (e) {
          if (e is SyncLiveChanged && !changed.isCompleted) {
            changed.complete(e.seq);
          }
        },
        onReconnected: () {},
      )..start();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final itemId = const Uuid().v4();
      final pushed = await client.pushBatch([await put(itemId, 0)]);
      expect((pushed['results'] as List).single['status'], 'applied');
      final seq = await changed.future.timeout(const Duration(seconds: 5));
      expect(seq, greaterThan(0));
      live.stop();

      // Rotation from this (only) device.
      final rotation = SyncRotation(client);
      final target = await rotation.start();
      expect(target, 2);
      expect(SyncCrypto.writeKeyVersion, 2);
      final during = await client.getAccountMe();
      expect((during['rotation'] as Map)['mode'], 'routine');
      expect(await rotation.follow(), isFalse, reason: 'already in step');

      // Not complete while an item is still under the old key.
      await expectLater(
        client.completeRotation(),
        throwsA(
          isA<SyncProtocolError>().having(
            (e) => e.code,
            'code',
            SyncErrorCode.conflict,
          ),
        ),
      );

      // The sweep: re-encrypt the item under the target key.
      final swept = await client.pushBatch([await put(itemId, 1)]);
      expect((swept['results'] as List).single['status'], 'applied');
      await client.completeRotation();
      await rotation.promotePending();
      expect(SyncCrypto.activeKeyVersion, 2);
      expect(SyncCrypto.pendingKeyVersion, isNull);

      final after = await client.getAccountMe();
      expect(after['active_key_version'], 2);
      expect((after['rotation'] as Map)['mode'], 'idle');
      expect(after['next_key_version'], 3);

      // An old-key write is now refused per item.
      SettingsStore.syncClockOffsetSeconds = 0;
      final oldKey = SyncMutation(
        op: 'put',
        operationId: const Uuid().v4(),
        itemId: const Uuid().v4(),
        baseVersion: 0,
        keyVersion: 1,
        blob: (await put(itemId, 5)).blob,
      );
      final refused = await client.pushBatch([oldKey]);
      expect(
        (refused['results'] as List).single['status'],
        'unsupported_key_version',
      );
    },
    skip: server == null ? 'set NEXXPASS_E2E_SERVER to run' : false,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
