import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../../core/utils/perf_log.dart';

import '../../core/constants/settings_store.dart';
import 'sync_crypto.dart';
import 'sync_lease.dart';
import 'sync_live_events.dart';
import 'sync_protocol_error.dart';

const int _maxSyncBatchRequestBytes = 900 * 1024;
const int _maxSyncBatchOperations = 100;
const int _maxAttachmentEnvelopeBytes = 10 * 1024 * 1024 + 64 * 1024;
const int _maxAttachmentHttpResponseBytes = 16 * 1024 * 1024;

/// Test seam for exercising client parsing without a live HTTP server.
typedef SyncRequestSender = Future<Map<String, dynamic>> Function({
  required String method,
  required String path,
  Map<String, dynamic>? bodyJson,
  bool isIdentity,
  int maxResponseBytes,
});

/// Mutation operation representation for NPSSv1 batch synchronization.
class SyncMutation {
  final String op; // 'put' or 'delete'
  final String operationId;
  final String itemId;
  final int baseVersion;
  final int? keyVersion;
  final String? blob;

  SyncMutation({
    required this.op,
    required this.operationId,
    required this.itemId,
    required this.baseVersion,
    this.keyVersion,
    this.blob,
  });

  Map<String, dynamic> toJson() {
    final map = <String, dynamic>{
      'op': op,
      'operation_id': operationId,
      'item_id': itemId,
      'base_version': baseVersion,
    };
    if (op != 'delete' && keyVersion != null) {
      map['key_version'] = keyVersion;
    }
    if (blob != null) map['blob'] = blob;
    return map;
  }

  factory SyncMutation.fromJson(Map<String, dynamic> json) {
    return SyncMutation(
      op: json['op'] as String,
      operationId: json['operation_id'] as String,
      itemId: json['item_id'] as String,
      baseVersion: (json['base_version'] as num).toInt(),
      keyVersion: (json['key_version'] as num?)?.toInt(),
      blob: json['blob'] as String?,
    );
  }
}

/// Pulled item from the sync server.
class PulledSyncItem {
  final String itemId;
  final int version;
  final int seq;
  final bool deleted;
  final String? deleteProof;
  final int? keyVersion;
  final String? blob;
  final String updatedAt;

  PulledSyncItem({
    required this.itemId,
    required this.version,
    required this.seq,
    required this.deleted,
    this.deleteProof,
    this.keyVersion,
    this.blob,
    required this.updatedAt,
  });

  factory PulledSyncItem.fromJson(Map<String, dynamic> json) {
    return PulledSyncItem(
      itemId: json['item_id'] as String,
      version: (json['version'] as num).toInt(),
      seq: (json['seq'] as num).toInt(),
      deleted: json['deleted'] as bool? ?? false,
      deleteProof: json['delete_proof'] as String?,
      keyVersion: (json['key_version'] as num?)?.toInt(),
      blob: json['blob'] as String?,
      updatedAt: json['updated_at'] as String? ?? '',
    );
  }
}

/// Response returned from POST /v1/sync/pull.
class PullPageResponse {
  final String syncSessionId;
  final List<PulledSyncItem> items;
  final int highWatermark;
  final int pageCursor;
  final bool done;
  final String pageReceipt;
  final String? continuationToken;

  /// Server checkpoint digest at [highWatermark], when advertised.
  final String? checkpointDigest;

  /// Opaque server-stored client MAC for [highWatermark], when present.
  final String? checkpointMac;

  bool get hasMore => !done;

  PullPageResponse({
    required this.syncSessionId,
    required this.items,
    required this.highWatermark,
    required this.pageCursor,
    required this.done,
    required this.pageReceipt,
    this.continuationToken,
    this.checkpointDigest,
    this.checkpointMac,
  });

  factory PullPageResponse.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'] as List<dynamic>? ?? [];
    return PullPageResponse(
      syncSessionId: json['sync_session_id'] as String? ?? '',
      items: rawItems
          .map((i) => PulledSyncItem.fromJson(i as Map<String, dynamic>))
          .toList(),
      highWatermark: (json['high_watermark'] as num?)?.toInt() ?? 0,
      pageCursor: (json['page_cursor'] as num?)?.toInt() ?? 0,
      done: json['done'] as bool? ?? true,
      pageReceipt: json['page_receipt'] as String? ?? '',
      continuationToken: json['continuation_token'] as String?,
      checkpointDigest: json['checkpoint_digest'] as String?,
      checkpointMac: json['checkpoint_mac'] as String?,
    );
  }
}

/// Capabilities advertised by `/v1/accounts/me`.
abstract class SyncCapabilities {
  static const String checkpointDigestV1 = 'sync.checkpoint_digest.v1';
}

/// Authoritative server metadata used to distinguish an empty account from a
/// newly enrolled device that should only pull existing account data.
class SyncServerMetadata {
  final int highWatermark;
  final int deviceCheckpoint;
  final bool hasSyncedItems;
  final bool isAccountCreator;

  /// Wire protocol version. Absent on legacy servers, which are treated as v1.
  final int protocolVersion;

  /// Optional features enabled by the server. Legacy servers advertise none.
  final Set<String> capabilities;

  const SyncServerMetadata({
    required this.highWatermark,
    required this.deviceCheckpoint,
    required this.hasSyncedItems,
    required this.isAccountCreator,
    this.protocolVersion = 1,
    this.capabilities = const <String>{},
  });

  bool supports(String capability) => capabilities.contains(capability);
}

class SyncDeviceSession {
  final String deviceId;
  final String deviceLabel;
  final String createdAt;
  final String? lastSeenAt;
  final String? firstSyncAt;
  final int lastSeenSeq;
  final int? accountHighWatermark;
  final int? ackedKeyVersion;
  final String? revokedAt;

  /// The device's X25519 public key (base64url), to wrap a new sync key for it.
  final String deviceX25519Pub;

  SyncDeviceSession({
    required this.deviceId,
    required this.deviceLabel,
    required this.createdAt,
    this.lastSeenAt,
    this.firstSyncAt,
    required this.lastSeenSeq,
    this.accountHighWatermark,
    this.ackedKeyVersion,
    this.revokedAt,
    this.deviceX25519Pub = '',
  });

  bool get isRevoked => revokedAt != null && revokedAt!.isNotEmpty;

  factory SyncDeviceSession.fromJson(
    Map<String, dynamic> json, {
    int? accountHighWatermark,
  }) {
    return SyncDeviceSession(
      deviceId: json['device_id'] as String? ?? '',
      deviceLabel: json['device_label'] as String? ?? 'Device',
      createdAt: json['created_at'] as String? ?? '',
      lastSeenAt: json['last_seen_at'] as String?,
      firstSyncAt: json['first_sync_at'] as String?,
      lastSeenSeq: (json['last_seen_seq'] as num?)?.toInt() ?? 0,
      accountHighWatermark: accountHighWatermark,
      ackedKeyVersion: (json['acked_key_version'] as num?)?.toInt(),
      revokedAt: json['revoked_at'] as String?,
      deviceX25519Pub: json['device_x25519_pub'] as String? ?? '',
    );
  }

  Map<String, dynamic> toJson() => {
    'device_id': deviceId,
    'device_label': deviceLabel,
    'created_at': createdAt,
    'last_seen_at': lastSeenAt,
    'first_sync_at': firstSyncAt,
    'last_seen_seq': lastSeenSeq,
    'acked_key_version': ackedKeyVersion,
    'revoked_at': revokedAt,
  };
}

/// Client for communicating with the NexxPass Zero-Knowledge Sync Server.
class SyncClient {
  @visibleForTesting
  static const int maxBatchRequestBytes = _maxSyncBatchRequestBytes;

  final SyncCrypto crypto;
  final HttpClient _httpClient;

  @visibleForTesting
  final SyncRequestSender? requestSender;
  int bytesSentThisCycle = 0;
  int bytesReceivedThisCycle = 0;
  int lastRequestBytes = 0;
  int lastResponseBytes = 0;

  SyncClient({SyncCrypto? crypto, HttpClient? httpClient, this.requestSender})
    : crypto = crypto ?? SyncCrypto.instance,
      _httpClient =
          httpClient ??
          (HttpClient()..connectionTimeout = const Duration(seconds: 10));

  @visibleForTesting
  static List<List<Map<String, dynamic>>> chunkBatchOperations(
    List<Map<String, dynamic>> operations,
  ) {
    final chunks = <List<Map<String, dynamic>>>[];
    var current = <Map<String, dynamic>>[];

    for (final operation in operations) {
      final candidate = [...current, operation];
      final candidateBytes = utf8
          .encode(jsonEncode({'operations': candidate}))
          .length;
      if (candidateBytes > _maxSyncBatchRequestBytes ||
          candidate.length > _maxSyncBatchOperations) {
        if (current.isEmpty) {
          throw ArgumentError(
            'A single sync operation exceeds the maximum request size.',
          );
        }
        chunks.add(current);
        current = [operation];
        final singleBytes = utf8
            .encode(jsonEncode({'operations': current}))
            .length;
        if (singleBytes > _maxSyncBatchRequestBytes) {
          throw ArgumentError(
            'A single sync operation exceeds the maximum request size.',
          );
        }
      } else {
        current = candidate;
      }
    }

    if (current.isNotEmpty) chunks.add(current);
    return chunks;
  }

  String get baseUrl {
    final url = SettingsStore.syncServerUrl.replaceAll(RegExp(r'/+$'), '');
    if (!SettingsStore.isAllowedSyncUrl(url)) {
      return SettingsStore.defaultSyncServerUrl;
    }
    return url;
  }

  /// Send a signed HTTP request to the sync server.
  static String? _unixFromHttpDate(String? value) {
    if (value == null) return null;
    try {
      return (HttpDate.parse(value).millisecondsSinceEpoch ~/ 1000).toString();
    } catch (_) {
      return null;
    }
  }

  /// Opens the live event stream (`GET /v1/sync/events`): signed like any
  /// device request, kept open by the server with a ping every 15 s. The
  /// caller reads and closes the response ([SyncLiveEvents]).
  Future<SyncEventsConnection> openSyncEvents() async {
    const path = '/v1/sync/events';
    final headers = await crypto.signHeaders(
      method: 'GET',
      path: path,
      bodyBytes: const <int>[],
      isIdentity: false,
    );
    final uri = Uri.parse('$baseUrl$path');
    if (!SettingsStore.isAllowedSyncUrl(uri.toString())) {
      throw HttpException(
        'Insecure HTTP sync URL is not permitted: $uri',
        uri: uri,
      );
    }
    final req = await _httpClient.openUrl('GET', uri);
    req.followRedirects = false;
    headers.forEach(req.headers.set);
    req.headers.set(HttpHeaders.acceptHeader, 'text/event-stream');
    req.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
    // Only the headers have a deadline; the body is open-ended by design.
    final response = await req.close().timeout(const Duration(seconds: 15));
    return SyncEventsConnection.fromResponse(response);
  }

  Future<Map<String, dynamic>> _sendSignedRequest({
    required String method,
    required String path,
    Map<String, dynamic>? bodyJson,
    bool isIdentity = false,
    int maxResponseBytes = 10 * 1024 * 1024,
    bool retriedForClock = false,
  }) async {
    final bodyBytes = bodyJson != null
        ? utf8.encode(jsonEncode(bodyJson))
        : const <int>[];
    final sender = requestSender;
    if (sender != null) {
      lastRequestBytes = bodyBytes.length;
      bytesSentThisCycle += bodyBytes.length;
      return sender(
        method: method,
        path: path,
        bodyJson: bodyJson,
        isIdentity: isIdentity,
        maxResponseBytes: maxResponseBytes,
      );
    }
    final requestWatch = Stopwatch()..start();
    final safePath = path.split('?').first;
    lastRequestBytes = bodyBytes.length;
    bytesSentThisCycle += bodyBytes.length;
    final headers = await crypto.signHeaders(
      method: method,
      path: path,
      bodyBytes: bodyBytes,
      isIdentity: isIdentity,
    );

    final uri = Uri.parse('$baseUrl$path');
    if (!SettingsStore.isAllowedSyncUrl(uri.toString())) {
      throw HttpException(
        'Insecure HTTP sync URL is not permitted: $uri',
        uri: uri,
      );
    }
    final req = await _httpClient.openUrl(method, uri);
    req.followRedirects = false;

    headers.forEach((k, v) {
      req.headers.set(k, v);
    });

    if (bodyBytes.isNotEmpty) {
      req.add(bodyBytes);
    }
    final resp = await req.close().timeout(const Duration(seconds: 15));

    final respText = await _readBoundedResponseBody(
      resp,
      maxBytes: maxResponseBytes,
    );
    final responseBytes = utf8.encode(respText).length;
    lastResponseBytes = responseBytes;
    bytesReceivedThisCycle += responseBytes;
    requestWatch.stop();
    perfLog(
      'sync.http method=$method path=$safePath request_bytes=${bodyBytes.length} response_bytes=$responseBytes elapsed_ms=${requestWatch.elapsedMilliseconds} status=${resp.statusCode}',
    );
    Map<String, dynamic> json = {};
    if (respText.isNotEmpty) {
      try {
        final decoded = jsonDecode(respText);
        if (decoded is Map<String, dynamic>) {
          json = decoded;
        }
      } catch (_) {
        // Non-JSON response (e.g. gateway HTML error or plain text)
      }
    }

    // Any answer carries the server's time: our header on accepted
    // requests, the standard Date header on every response (including a
    // rejected timestamp, which is what a wrong device clock produces).
    SyncLease.record(
      serverTime:
          resp.headers.value('x-nexxpass-server-time') ??
          _unixFromHttpDate(resp.headers.value(HttpHeaders.dateHeader)),
      leaseExpires: resp.statusCode >= 200 && resp.statusCode < 300
          ? resp.headers.value('x-nexxpass-lease-expires')
          : null,
    );
    if (resp.statusCode >= 200 && resp.statusCode < 300) {
      return json;
    }

    final errorBody = json['error'];
    // A wrong device clock: the offset was just learned from the Date
    // header, so one retry carries a timestamp the server accepts.
    if (!retriedForClock &&
        errorBody is Map &&
        errorBody['code'] == 'timestamp_out_of_range' &&
        SettingsStore.syncClockOffsetSeconds != 0) {
      return _sendSignedRequest(
        method: method,
        path: path,
        bodyJson: bodyJson,
        isIdentity: isIdentity,
        maxResponseBytes: maxResponseBytes,
        retriedForClock: true,
      );
    }
    final fallbackMessage = respText.isNotEmpty && respText.length < 200
        ? respText
        : 'HTTP ${resp.statusCode}';
    // New servers advertise a stable canonical code; old servers only send the
    // legacy lowercase code. Accept both and keep the legacy shape readable.
    throw SyncProtocolError.fromErrorBody(
      body: errorBody is Map<String, dynamic>
          ? errorBody
          : <String, dynamic>{'code': 'http_${resp.statusCode}'},
      statusCode: resp.statusCode,
      uri: uri,
      fallbackMessage: fallbackMessage,
    );
  }

  /// Register a new account and primary device on the sync server.
  Future<Map<String, dynamic>> registerAccount({
    String? deviceLabel,
    List<int>? accountId,
    List<int>? identityEd25519Pub,
    List<int>? identityX25519Pub,
    List<int>? recoveryWrap,
    List<int>? deviceWrap,
  }) async {
    await crypto.init();
    final label =
        deviceLabel ?? (Platform.isAndroid ? 'Android Phone' : 'Mobile Device');
    final accId = accountId != null
        ? SyncCrypto.base64UrlNoPad(accountId)
        : crypto.accountIdBase64Url;
    final idEdPub = identityEd25519Pub != null
        ? SyncCrypto.base64UrlNoPad(identityEd25519Pub)
        : await crypto.identityPublicKeyBase64Url;
    final idXPub = identityX25519Pub != null
        ? SyncCrypto.base64UrlNoPad(identityX25519Pub)
        : await crypto.identityX25519PublicKeyBase64Url;
    final devXPub = await crypto.deviceX25519PublicKeyBase64Url;
    final syncKey = crypto.getSyncKey(keyVersion: SyncCrypto.activeKeyVersion);
    final recWrapBytes =
        recoveryWrap ??
        await crypto.wrapForRecovery(
          syncKey: syncKey,
          identityX25519Pub:
              identityX25519Pub ??
              SyncCrypto.decodeBase64Url(
                await crypto.identityX25519PublicKeyBase64Url,
              ),
          keyVersion: SyncCrypto.activeKeyVersion,
        );
    final devWrapBytes =
        deviceWrap ??
        await crypto.wrapForDevice(
          syncKey: syncKey,
          deviceX25519Pub: SyncCrypto.decodeBase64Url(devXPub),
          deviceId: crypto.deviceId,
          keyVersion: SyncCrypto.activeKeyVersion,
        );
    final recWrap = SyncCrypto.base64UrlNoPad(recWrapBytes);
    final devWrap = SyncCrypto.base64UrlNoPad(devWrapBytes);

    final body = {
      'account_id': accId,
      'identity_ed25519_pub': idEdPub,
      'identity_x25519_pub': idXPub,
      'derivation_version': 1,
      'recovery_wrap': recWrap,
      'device': {
        'device_id': crypto.deviceId,
        'device_ed25519_pub': await crypto.devicePublicKeyBase64Url,
        'device_x25519_pub': devXPub,
        'device_label': label,
        'wrap': devWrap,
      },
    };

    final bodyBytes = utf8.encode(jsonEncode(body));
    final headers = await crypto.signHeaders(
      method: 'POST',
      path: '/v1/accounts',
      bodyBytes: bodyBytes,
      isIdentity: true,
    );

    final uri = Uri.parse('$baseUrl/v1/accounts');
    if (!SettingsStore.isAllowedSyncUrl(uri.toString())) {
      throw HttpException(
        'Insecure HTTP sync URL is not permitted: $uri',
        uri: uri,
      );
    }
    final req = await _httpClient.postUrl(uri);
    req.followRedirects = false;

    headers.forEach((k, v) {
      req.headers.set(k, v);
    });

    req.add(bodyBytes);
    final resp = await req.close().timeout(const Duration(seconds: 15));
    final respText = await _readBoundedResponseBody(resp);

    if (resp.statusCode == 201) {
      SettingsStore.syncRegisteredOnServer = true;
      return jsonDecode(respText) as Map<String, dynamic>;
    } else if (resp.statusCode == 409) {
      SettingsStore.syncRegisteredOnServer = true;
      return {'status': 'exists'};
    }

    throw HttpException(
      'Registration failed (${resp.statusCode}): $respText',
      uri: uri,
    );
  }

  /// Push a batch of item mutations (creates, updates, deletes) via POST /v1/sync/batch.
  Future<Map<String, dynamic>> pushBatch(List<SyncMutation> mutations) async {
    if (mutations.isEmpty) return {'results': []};

    final operations = <Map<String, dynamic>>[];
    for (final mutation in mutations) {
      final operation = mutation.toJson();
      if (mutation.op == 'delete') {
        operation['delete_proof'] = await crypto.signDeleteProof(
          itemId: mutation.itemId,
          baseVersion: mutation.baseVersion,
        );
      }

      operations.add(operation);
    }

    final results = <dynamic>[];
    int? newWatermark;
    final chunks = chunkBatchOperations(operations);
    var chunkNumber = 0;
    for (final chunk in chunks) {
      chunkNumber++;
      final chunkBytes = utf8.encode(jsonEncode({'operations': chunk})).length;
      final chunkWatch = Stopwatch()..start();
      final response = await _sendSignedRequest(
        method: 'POST',
        path: '/v1/sync/batch',
        bodyJson: {'operations': chunk},
      );
      final chunkResults = response['results'];
      if (chunkResults is! List) {
        throw const FormatException(
          'Sync batch response is missing its results list.',
        );
      }
      final responseWatermark = (response['new_watermark'] as num?)?.toInt();
      if (responseWatermark != null) {
        newWatermark = responseWatermark;
      }
      results.addAll(chunkResults);
      chunkWatch.stop();
      final statusCounts = <String, int>{};
      for (final result in chunkResults) {
        if (result is Map<String, dynamic>) {
          final status = result['status'] as String? ?? 'missing';
          statusCounts[status] = (statusCounts[status] ?? 0) + 1;
        }
      }
      perfLog(
        'sync.push.batch batch=$chunkNumber/${chunks.length} items=${chunk.length} request_bytes=$chunkBytes elapsed_ms=${chunkWatch.elapsedMilliseconds} statuses=$statusCounts',
      );
    }
    return {'results': results, 'new_watermark': ?newWatermark};
  }

  /// Fetch the authoritative state of one item (used for conflict copies).
  Future<Map<String, dynamic>> getSyncItem(String itemId) =>
      _sendSignedRequest(method: 'GET', path: '/v1/sync/items/$itemId');

  /// Upload an opaque, end-to-end encrypted attachment envelope.
  Future<void> putAttachment({
    required String recordId,
    required String attachmentId,
    required int keyVersion,
    required List<int> envelope,
  }) async {
    if (envelope.isEmpty || envelope.length > _maxAttachmentEnvelopeBytes) {
      throw const FormatException('Attachment envelope size is invalid.');
    }
    final response = await _sendSignedRequest(
      method: 'PUT',
      path: '/v1/sync/attachments/$recordId/$attachmentId',
      bodyJson: {
        'key_version': keyVersion,
        'blob': SyncCrypto.base64UrlNoPad(envelope),
      },
    );
    if (response['status'] != 'stored') {
      throw const FormatException('Attachment upload response is invalid.');
    }
  }

  /// Download one opaque encrypted attachment envelope.
  Future<Map<String, dynamic>> getAttachment({
    required String recordId,
    required String attachmentId,
  }) => _sendSignedRequest(
    method: 'GET',
    path: '/v1/sync/attachments/$recordId/$attachmentId',
    maxResponseBytes: _maxAttachmentHttpResponseBytes,
  );

  /// Delete server-side blobs no longer referenced by the record's latest version.
  Future<void> reconcileAttachments({
    required String recordId,
    required List<String> keepIds,
  }) async {
    await _sendSignedRequest(
      method: 'POST',
      path: '/v1/sync/attachments/$recordId/reconcile',
      bodyJson: {'keep_ids': keepIds},
    );
  }

  /// Pull incremental changes from the server via POST /v1/sync/pull.
  Future<PullPageResponse> pullChanges({
    int checkpoint = 0,
    int pageSize = 100,
    String? continuationToken,
  }) async {
    final Map<String, dynamic> body;
    if (continuationToken != null && continuationToken.isNotEmpty) {
      body = {'continuation_token': continuationToken};
    } else {
      body = {'checkpoint': checkpoint, 'page_size': pageSize};
    }

    final json = await _sendSignedRequest(
      method: 'POST',
      path: '/v1/sync/pull',
      bodyJson: body,
    );

    return PullPageResponse.fromJson(json);
  }

  /// Acknowledge a pulled sync page via POST /v1/sync/ack.
  Future<void> ackChanges({
    required String syncSessionId,
    required int terminalSeq,
    required String pageReceipt,
    String? checkpointMac,
  }) async {
    final body = <String, dynamic>{
      'sync_session_id': syncSessionId,
      'terminal_seq': terminalSeq,
      'page_receipt': pageReceipt,
    };
    if (checkpointMac != null && checkpointMac.isNotEmpty) {
      body['checkpoint_mac'] = checkpointMac;
    }

    await _sendSignedRequest(
      method: 'POST',
      path: '/v1/sync/ack',
      bodyJson: body,
    );
  }

  /// List all active devices and sessions associated with the sync account via GET /v1/devices.
  Future<SyncServerMetadata?> getSyncServerMetadata() async {
    final json = await _sendSignedRequest(
      method: 'GET',
      path: '/v1/accounts/me',
    );
    final checkpoint = json['checkpoint'];
    final device = json['device'];
    if (checkpoint is! Map<String, dynamic> ||
        device is! Map<String, dynamic>) {
      return null;
    }
    int? readInt(Object? value) => value is num ? value.toInt() : null;
    final highWatermark = readInt(json['high_watermark']);
    final deviceCheckpoint = readInt(checkpoint['last_seen_seq']);
    final hasSyncedItems = json['has_synced_items'];
    final isAccountCreator = device['is_account_creator'];
    if (highWatermark == null ||
        deviceCheckpoint == null ||
        hasSyncedItems is! bool ||
        isAccountCreator is! bool) {
      return null;
    }
    final protocolVersion = json['protocol_version'] is num
        ? (json['protocol_version'] as num).toInt()
        : 1;
    final rawCapabilities = json['capabilities'];
    final capabilities = rawCapabilities is List
        ? rawCapabilities.whereType<String>().toSet()
        : const <String>{};
    return SyncServerMetadata(
      highWatermark: highWatermark,
      deviceCheckpoint: deviceCheckpoint,
      hasSyncedItems: hasSyncedItems,
      isAccountCreator: isAccountCreator,
      protocolVersion: protocolVersion,
      capabilities: capabilities,
    );
  }

  Future<List<SyncDeviceSession>> listDevices() async {
    final json = await _sendSignedRequest(method: 'GET', path: '/v1/devices');
    final list = json['devices'] as List<dynamic>? ?? [];
    final accountHighWatermark = (json['high_watermark'] as num?)?.toInt();
    return list
        .map(
          (item) => SyncDeviceSession.fromJson(
            item as Map<String, dynamic>,
            accountHighWatermark: accountHighWatermark,
          ),
        )
        .toList();
  }

  /// Revoke a device / active session from the account via DELETE /v1/devices/{device_id}.
  ///
  /// Returns the server payload including `was_last_device`, `remaining_active_devices`,
  /// `account_status`, `deletion_grace_days`, and `deletion_scheduled_at`.
  Future<Map<String, dynamic>> revokeDevice(String deviceId) async {
    return _sendSignedRequest(method: 'DELETE', path: '/v1/devices/$deviceId');
  }

  /// Cancels a scheduled 10-day account deletion via POST /v1/accounts/deletion/cancel
  /// (signed with the account identity key during recovery).
  Future<Map<String, dynamic>> cancelAccountDeletion() async {
    return _sendSignedRequest(
      method: 'POST',
      path: '/v1/accounts/deletion/cancel',
      isIdentity: true,
    );
  }

  /// Registers a newly paired device session on the sync server via POST /v1/devices.
  ///
  /// Signed using the account's master identity private key.
  Future<void> registerDevice({
    required String deviceId,
    required String deviceEd25519Pub,
    required String deviceX25519Pub,
    required String deviceLabel,
    List<int>? deviceWrap,
  }) async {
    final syncKey = crypto.getSyncKey(keyVersion: SyncCrypto.activeKeyVersion);
    final wrapBytes =
        deviceWrap ??
        await crypto.wrapForDevice(
          syncKey: syncKey,
          deviceX25519Pub: SyncCrypto.decodeBase64Url(deviceX25519Pub),
          deviceId: deviceId,
          keyVersion: SyncCrypto.activeKeyVersion,
        );
    final wrap = SyncCrypto.base64UrlNoPad(wrapBytes);
    final body = {
      'device_id': deviceId,
      'device_ed25519_pub': deviceEd25519Pub,
      'device_x25519_pub': deviceX25519Pub,
      'device_label': deviceLabel,
      'wrap': wrap,
    };

    await _sendSignedRequest(
      method: 'POST',
      path: '/v1/devices',
      bodyJson: body,
      isIdentity: true,
    );
  }

  /// Creates a pairing challenge on the server for a new device via POST /v1/pairings (§14.1).
  Future<Map<String, dynamic>> createPairingChallenge({
    required String targetAccountId,
    required String deviceId,
    required String deviceEd25519Pub,
    required String deviceX25519Pub,
    required String deviceLabel,
    String? inviteId,
    String? inviteProof,
  }) async {
    final body = {
      'target_account_id': targetAccountId,
      'device_id': deviceId,
      'device_ed25519_pub': deviceEd25519Pub,
      'device_x25519_pub': deviceX25519Pub,
      'device_label': deviceLabel,
      if (inviteId != null && inviteId.isNotEmpty) 'invite_id': inviteId,
      if (inviteProof != null && inviteProof.isNotEmpty)
        'invite_proof': inviteProof,
    };

    final uri = Uri.parse('$baseUrl/v1/pairings');
    if (!SettingsStore.isAllowedSyncUrl(uri.toString())) {
      throw HttpException(
        'Insecure HTTP sync URL is not permitted: $uri',
        uri: uri,
      );
    }
    final req = await _httpClient.postUrl(uri);
    req.followRedirects = false;
    req.headers.set('content-type', 'application/json');
    req.headers.set('x-nexxpass-protocol', '1');
    req.add(utf8.encode(jsonEncode(body)));
    final resp = await req.close().timeout(const Duration(seconds: 15));
    final bodyText = await _readBoundedResponseBody(
      resp,
      maxBytes: 1 * 1024 * 1024,
    );
    if (resp.statusCode != 200 &&
        resp.statusCode != 201 &&
        resp.statusCode != 202) {
      throw HttpException(
        'Pairing challenge failed: HTTP ${resp.statusCode}',
        uri: uri,
      );
    }
    return jsonDecode(bodyText) as Map<String, dynamic>;
  }

  /// Polls for pending pairing requests bound to a source-displayed [inviteId]
  /// via GET /v1/pairings/pending/{invite_id}.
  Future<List<Map<String, dynamic>>> listPendingPairingsForInvite(
    String inviteId,
  ) async {
    final res = await _sendSignedRequest(
      method: 'GET',
      path: '/v1/pairings/pending/$inviteId',
    );
    final raw = res['pairings'];
    if (raw is! List) return const [];
    return raw.whereType<Map<String, dynamic>>().toList(growable: false);
  }

  /// Approves a pending pairing challenge via POST /v1/pairings/{pairing_id}/approve (§14.3).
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
    final body = {
      'pairing_id': pairingId,
      'account_id': accountId,
      'device_id': deviceId,
      'device_ed25519_pub': deviceEd25519Pub,
      'device_x25519_pub': deviceX25519Pub,
      'expiry': expiry,
      'active_key_version': activeKeyVersion,
      'wrap': wrap,
      'target_key_version': ?targetKeyVersion,
      'target_wrap': ?targetWrap,
    };

    return await _sendSignedRequest(
      method: 'POST',
      path: '/v1/pairings/$pairingId/approve',
      bodyJson: body,
      isIdentity: isIdentity,
    );
  }

  /// Submits an encrypted pairing relay payload for a new device via POST /v1/pairings/relay.
  ///
  /// Signed using the active device's Ed25519 private key.
  Future<void> submitPairingRelay({
    required String deviceId,
    required String encryptedPayload,
  }) async {
    final body = {'device_id': deviceId, 'encrypted_payload': encryptedPayload};

    await _sendSignedRequest(
      method: 'POST',
      path: '/v1/pairings/relay',
      bodyJson: body,
      isIdentity: false,
    );
  }

  /// Polls for an active pairing relay payload for a device via GET /v1/pairings/relay/{device_id}.
  ///
  /// Unauthenticated request made by the device waiting to be paired.
  Future<Map<String, dynamic>> getPairingRelay(String deviceId) async {
    final uri = Uri.parse('$baseUrl/v1/pairings/relay/$deviceId');
    if (!SettingsStore.isAllowedSyncUrl(uri.toString())) {
      throw HttpException(
        'Insecure HTTP sync URL is not permitted: $uri',
        uri: uri,
      );
    }
    final req = await _httpClient.getUrl(uri);
    req.followRedirects = false;
    req.headers.set('content-type', 'application/json');
    final resp = await req.close().timeout(const Duration(seconds: 15));
    if (resp.statusCode == 404) {
      await _readBoundedResponseBody(resp, maxBytes: 64 * 1024);
      return {'status': 'pending'};
    }
    final bodyText = await _readBoundedResponseBody(
      resp,
      maxBytes: 2 * 1024 * 1024,
    );
    if (resp.statusCode != 200 && resp.statusCode != 201) {
      throw HttpException(
        'Failed to fetch pairing relay: HTTP ${resp.statusCode}',
        uri: uri,
      );
    }
    return jsonDecode(bodyText) as Map<String, dynamic>;
  }

  static Future<String> _readBoundedResponseBody(
    HttpClientResponse resp, {
    int maxBytes = 10 * 1024 * 1024,
    Duration chunkTimeout = const Duration(seconds: 15),
  }) async {
    final builder = BytesBuilder(copy: false);
    var totalBytes = 0;
    await for (final chunk in resp.timeout(chunkTimeout)) {
      totalBytes += chunk.length;
      if (totalBytes > maxBytes) {
        throw HttpException(
          'Response exceeded maximum allowed size of $maxBytes bytes',
        );
      }
      builder.add(chunk);
    }
    return utf8.decode(builder.takeBytes());
  }

  /// Fetches recovery wraps from GET /v1/accounts/recovery using identity signature.
  Future<List<Map<String, dynamic>>> getRecoveryWraps() async {
    final res = await _sendSignedRequest(
      method: 'GET',
      path: '/v1/accounts/recovery',
      isIdentity: true,
    );
    final wraps = res['wraps'] as List<dynamic>? ?? [];
    return wraps.cast<Map<String, dynamic>>();
  }

  // ── Key rotation (§11 of the server plan) ────────────────────────────────

  /// Starts a rotation to [expectedTargetKeyVersion] with one wrap of the new
  /// key per active device and one for recovery. The server refuses with a
  /// conflict if another rotation is under way or the version moved on.
  Future<Map<String, dynamic>> startRotation({
    required String mode,
    required int expectedTargetKeyVersion,
    required List<int> recoveryWrap,
    required Map<String, List<int>> deviceWraps,
  }) => _sendSignedRequest(
    method: 'POST',
    path: '/v1/rotation/start',
    bodyJson: {
      'mode': mode,
      'expected_target_key_version': expectedTargetKeyVersion,
      'recovery_wrap': SyncCrypto.base64UrlNoPad(recoveryWrap),
      'device_wraps': [
        for (final e in deviceWraps.entries)
          {'device_id': e.key, 'wrap': SyncCrypto.base64UrlNoPad(e.value)},
      ],
    },
  );

  /// Confirms this device stored the target key durably.
  Future<Map<String, dynamic>> ackRotation(int keyVersion) =>
      _sendSignedRequest(
        method: 'POST',
        path: '/v1/rotation/ack',
        bodyJson: {'key_version': keyVersion},
      );

  /// Renews the sweep owner's 15-minute lease.
  Future<Map<String, dynamic>> heartbeatRotation() => _sendSignedRequest(
    method: 'POST',
    path: '/v1/rotation/heartbeat',
    bodyJson: const {},
  );

  /// Claims an expired lease to continue someone else's sweep.
  Future<Map<String, dynamic>> resumeRotation() => _sendSignedRequest(
    method: 'POST',
    path: '/v1/rotation/resume',
    bodyJson: const {},
  );

  /// Finishes the rotation once no live item is under an older key.
  Future<Map<String, dynamic>> completeRotation() => _sendSignedRequest(
    method: 'POST',
    path: '/v1/rotation/complete',
    bodyJson: const {},
  );

  /// Abandons a routine rotation that has not written anything yet.
  Future<Map<String, dynamic>> abortRotation() => _sendSignedRequest(
    method: 'POST',
    path: '/v1/rotation/abort',
    bodyJson: const {},
  );

  /// Fetches current account status, active key version, and sync policies
  /// via GET /v1/accounts/me.
  Future<Map<String, dynamic>> getAccountMe() =>
      _sendSignedRequest(method: 'GET', path: '/v1/accounts/me');

  /// Disables cloud sync on the server via POST /v1/accounts/disable-sync.
  ///
  /// Purges all server-stored encrypted items, attachments, wraps, and sessions,
  /// and marks other active devices as revoked.
  Future<Map<String, dynamic>> disableSync() =>
      _sendSignedRequest(method: 'POST', path: '/v1/accounts/disable-sync');

  void close() {
    _httpClient.close();
  }
}
