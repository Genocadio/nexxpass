part of '../browser_extension_bridge.dart';

// Browser extension bridge: X25519 handshake, AES-GCM IPC envelopes and
// signed-request verification (replay window, canonical JSON, constant-time
// compare).

const int _replayWindowMs = 5 * 60 * 1000;

final crypt.X25519 _ecdh = crypt.X25519();

final crypt.Hkdf _hkdf = crypt.Hkdf(
  hmac: crypt.Hmac.sha256(),
  outputLength: 32,
);

final crypt.AesGcm _aesGcm = crypt.AesGcm.with256bits();

final List<int> _ipcHkdfInfo = utf8.encode('nexxpass-ipc-v2');

/// Ephemeral X25519 ECDH + HKDF-SHA256 handshake for end-to-end AES-256-GCM
/// encryption of all sensitive IPC payloads (passwords, masterPassword, TOTP).
Future<Map<String, dynamic>> _handleHandshake(
  String id,
  Map<String, dynamic> params,
  _BrowserSession session,
) async {
  final clientPubB64 = (params['clientPublicKey'] as String?)?.trim() ?? '';
  if (clientPubB64.isEmpty) {
    return _err(id, 'INVALID_PARAMS', 'Missing clientPublicKey.');
  }
  final Uint8List rawClientPub;
  try {
    rawClientPub = base64Decode(clientPubB64);
  } catch (_) {
    return _err(id, 'INVALID_PARAMS', 'Malformed clientPublicKey base64.');
  }
  if (rawClientPub.length != 32) {
    return _err(
      id,
      'INVALID_PARAMS',
      'clientPublicKey must be a 32-byte raw X25519 public key.',
    );
  }

  final clientPublicKey = crypt.SimplePublicKey(
    rawClientPub,
    type: crypt.KeyPairType.x25519,
  );

  final serverKeyPair = await _ecdh.newKeyPair();
  final serverPublicKey = await serverKeyPair.extractPublicKey();
  final sharedSecret = await _ecdh.sharedSecretKey(
    keyPair: serverKeyPair,
    remotePublicKey: clientPublicKey,
  );

  final rng = Random.secure();
  final saltBytes = List<int>.generate(16, (_) => rng.nextInt(256));
  final hkdfSalt = base64Encode(saltBytes);
  final aesKey = await _hkdf.deriveKey(
    secretKey: sharedSecret,
    nonce: saltBytes,
    info: _ipcHkdfInfo,
  );
  session.ipcAesKey = aesKey;

  return _ok(id, {
    'serverPublicKey': base64Encode(serverPublicKey.bytes),
    'hkdfSalt': hkdfSalt,
    'cipher': 'X25519-HKDF-SHA256-AES256GCM',
  });
}

Future<Map<String, dynamic>> _encryptIpcJson(
  crypt.SecretKey key,
  Map<String, dynamic> data,
  List<int> aad,
) async {
  final rng = Random.secure();
  final iv = List<int>.generate(12, (_) => rng.nextInt(256));
  final plaintext = utf8.encode(jsonEncode(data));
  final box = await _aesGcm.encrypt(
    plaintext,
    secretKey: key,
    nonce: iv,
    aad: aad,
  );
  return {
    'iv': base64Encode(box.nonce),
    'ct': base64Encode(box.cipherText),
    'tag': base64Encode(box.mac.bytes),
  };
}

Future<Map<String, dynamic>> _decryptIpcJson(
  crypt.SecretKey key,
  Map<String, dynamic> encrypted,
  List<int> aad,
) async {
  final iv = base64Decode((encrypted['iv'] as String?) ?? '');
  final ct = base64Decode((encrypted['ct'] as String?) ?? '');
  final tag = base64Decode((encrypted['tag'] as String?) ?? '');
  final box = crypt.SecretBox(ct, nonce: iv, mac: crypt.Mac(tag));
  final plaintext = await _aesGcm.decrypt(box, secretKey: key, aad: aad);
  final decoded = jsonDecode(utf8.decode(plaintext));
  if (decoded is Map) {
    return decoded.cast<String, dynamic>();
  }
  return const <String, dynamic>{};
}

Map<String, dynamic>? _verifyRequest(
  String id,
  Map<String, dynamic> request,
  _BrowserSession session,
) {
  final keyB64 = session.sessionKey;
  if (keyB64 == null || keyB64.isEmpty) {
    return _err(
      id,
      'SESSION_REQUIRED',
      'No active extension session. Unlock vault first.',
    );
  }

  final timestamp = (request['timestamp'] as num?)?.toInt();
  final nowMs = DateTime.now().millisecondsSinceEpoch;
  if (timestamp == null || (nowMs - timestamp).abs() > _replayWindowMs) {
    return _err(
      id,
      'TIMESTAMP_EXPIRED',
      'Request timestamp outside 5-minute window.',
    );
  }

  final nonce = (request['nonce'] as String?) ?? '';
  if (nonce.isEmpty) {
    return _err(id, 'INVALID_NONCE', 'Missing request nonce.');
  }
  session.seenNonces.removeWhere(
    (_, ts) => (nowMs - ts).abs() > _replayWindowMs,
  );
  if (session.seenNonces.containsKey(nonce)) {
    return _err(id, 'REPLAY_DETECTED', 'Duplicate request nonce.');
  }

  final signature = ((request['signature'] as String?) ?? '').toLowerCase();
  if (signature.isEmpty) {
    return _err(id, 'MISSING_SIGNATURE', 'Missing HMAC-SHA256 signature.');
  }

  final body = Map<String, dynamic>.from(request)
    ..remove('signature')
    ..remove('_callerBrowser');
  final canonical = _canonicalJson(body);
  final hmac = Hmac(sha256, base64Decode(keyB64));
  final expected = hmac
      .convert(utf8.encode(canonical))
      .toString()
      .toLowerCase();

  if (!_constantTimeEquals(signature, expected)) {
    return _err(id, 'INVALID_SIGNATURE', 'Invalid HMAC-SHA256 signature.');
  }

  session.seenNonces[nonce] = nowMs;
  return null;
}

String _canonicalJson(Object? value) {
  if (value is List) {
    return '[${value.map(_canonicalJson).join(',')}]';
  }
  if (value is Map) {
    final keys = value.keys.map((k) => k.toString()).toList()..sort();
    final entries = keys.map(
      (k) => '${jsonEncode(k)}:${_canonicalJson(value[k])}',
    );
    return '{${entries.join(',')}}';
  }
  return jsonEncode(value);
}

bool _constantTimeEquals(String a, String b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return diff == 0;
}

String _generateSessionKey() {
  final rng = Random.secure();
  final bytes = List<int>.generate(32, (_) => rng.nextInt(256));
  return base64Encode(bytes);
}
