import 'dart:async';

import 'package:nexxpass/services/sync/sync_client.dart';

/// Hermetic fake of [SyncClient] for unit and widget tests.
/// Avoids all live network calls and simulates in-memory relay and registration.
class FakeSyncClient extends SyncClient {
  final Map<String, String> _relays = {};
  final List<SyncMutation> pushedMutations = [];
  bool registerAccountCalled = false;
  bool registerDeviceCalled = false;
  SyncServerMetadata? serverMetadata;
  int metadataCalls = 0;

  @override
  Future<Map<String, dynamic>> registerAccount({
    String? deviceLabel,
    List<int>? accountId,
    List<int>? identityEd25519Pub,
    List<int>? identityX25519Pub,
    List<int>? recoveryWrap,
    List<int>? deviceWrap,
  }) async {
    registerAccountCalled = true;
    return {'status': 'created'};
  }

  @override
  Future<Map<String, dynamic>> pushBatch(List<SyncMutation> mutations) async {
    pushedMutations.addAll(mutations);
    return {
      'results': mutations.map((m) {
        return {
          'operation_id': m.operationId,
          'status': 'applied',
          'version': m.baseVersion + 1,
        };
      }).toList(),
    };
  }

  @override
  Future<PullPageResponse> pullChanges({
    int checkpoint = 0,
    int pageSize = 100,
    String? continuationToken,
  }) async {
    return PullPageResponse(
      items: [],
      highWatermark: checkpoint,
      done: true,
      pageCursor: checkpoint,
      syncSessionId: 'fake-session-id',
      pageReceipt: 'fake-receipt',
    );
  }

  @override
  Future<void> ackChanges({
    required String syncSessionId,
    required int terminalSeq,
    required String pageReceipt,
    String? checkpointMac,
  }) async {}

  @override
  Future<Map<String, dynamic>> getSyncItem(String itemId) async => {
    'item_id': itemId,
    'version': 1,
    'seq': 1,
    'deleted': true,
  };

  @override
  Future<SyncServerMetadata?> getSyncServerMetadata() async {
    metadataCalls++;
    return serverMetadata;
  }

  @override
  Future<List<SyncDeviceSession>> listDevices() async => [];

  @override
  Future<Map<String, dynamic>> revokeDevice(String deviceId) async => {
    'device_id': deviceId,
    'active_key_version': 1,
    'was_last_device': false,
    'remaining_active_devices': 1,
    'account_status': 'active',
    'deletion_grace_days': 10,
  };

  @override
  Future<Map<String, dynamic>> cancelAccountDeletion() async => {
    'status': 'active',
  };

  @override
  Future<void> registerDevice({
    required String deviceId,
    required String deviceEd25519Pub,
    required String deviceX25519Pub,
    required String deviceLabel,
    List<int>? deviceWrap,
  }) async {
    registerDeviceCalled = true;
  }

  @override
  Future<Map<String, dynamic>> createPairingChallenge({
    required String targetAccountId,
    required String deviceId,
    required String deviceEd25519Pub,
    required String deviceX25519Pub,
    required String deviceLabel,
    String? inviteId,
    String? inviteProof,
  }) async {
    return {
      'pairing_id': '11111111-2222-3333-4444-555555555555',
      'expires_at': '2099-01-01T00:00:00Z',
      'device_pub_digest': '00' * 32,
    };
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
    return {'device_id': deviceId, 'active_key_version': activeKeyVersion};
  }

  @override
  Future<void> submitPairingRelay({
    required String deviceId,
    required String encryptedPayload,
  }) async {
    _relays[deviceId] = encryptedPayload;
  }

  @override
  Future<Map<String, dynamic>> getPairingRelay(String deviceId) async {
    if (_relays.containsKey(deviceId)) {
      return {'status': 'ready', 'encrypted_payload': _relays[deviceId]};
    }
    return {'status': 'pending'};
  }

  @override
  Future<List<Map<String, dynamic>>> getRecoveryWraps() async => [];

  @override
  void close() {}
}
