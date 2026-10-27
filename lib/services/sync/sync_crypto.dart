import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart' as crypto_pkg;
import 'package:cryptography/cryptography.dart';
import 'package:uuid/uuid.dart';

import '../../core/constants/settings_store.dart';

/// Cryptographic helper for the NexxPass Zero-Knowledge Sync Protocol (NPSSv1).
///
/// Implements Ed25519 canonical request signing, X25519 key derivation for
/// pairing ceremonies, and persistent device and identity keypair management.
class SyncCrypto {
  static final SyncCrypto instance = SyncCrypto._();
  SyncCrypto._();

  static final Ed25519 _ed25519 = Ed25519();
  static final X25519 _x25519 = X25519();
  static const Uuid _uuid = Uuid();

  SimpleKeyPair? _deviceSigningKeyPair;
  SimplePublicKey? _devicePublicKey;
  SimpleKeyPair? _deviceX25519KeyPair;
  SimplePublicKey? _deviceX25519PublicKey;

  SimpleKeyPair? _identitySigningKeyPair;
  SimplePublicKey? _identityPublicKey;
  SimpleKeyPair? _identityX25519KeyPair;
  SimplePublicKey? _identityX25519PublicKey;

  String? _deviceId;
  List<int>? _accountId;
  List<int>? _identitySeed;

  /// Helper to base64url encode without '=' padding (RFC 4648).
  static String base64UrlNoPad(List<int> bytes) {
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  /// Helper to decode base64url with or without padding.
  static Uint8List decodeBase64Url(String input) {
    var normalized = input.replaceAll('-', '+').replaceAll('_', '/');
    while (normalized.length % 4 != 0) {
      normalized += '=';
    }
    return base64.decode(normalized);
  }

  /// Converts a standard UUID string (32 hex characters with hyphens) to 16 raw bytes.
  static Uint8List uuidToBytes(String uuid) {
    final clean = uuid.replaceAll('-', '').trim();
    if (clean.length != 32) {
      throw ArgumentError('Invalid UUID length: $uuid');
    }
    final result = Uint8List(16);
    for (var i = 0; i < 16; i++) {
      result[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return result;
  }

  /// Returns lower-case hex string of SHA-256 digest.
  static String sha256Hex(List<int> bytes) {
    return crypto_pkg.sha256.convert(bytes).toString();
  }

  /// Generates a valid 105-byte wrap payload (version 1 byte + 104 payload bytes).
  List<int> generateMockWrap() {
    final wrap = List<int>.filled(105, 0);
    wrap[0] = 0x01; // Version 1
    final rnd = _generateRandomBytes(104);
    for (var i = 0; i < 104; i++) {
      wrap[i + 1] = rnd[i];
    }
    return wrap;
  }

  /// Initialize or load device keys and account ID from persistent storage.
  Future<void> init() async {
    // 1. Device ID (UUIDv4)
    var devId = SettingsStore.syncDeviceId;
    if (devId.isEmpty) {
      devId = _uuid.v4();
      SettingsStore.syncDeviceId = devId;
    }
    _deviceId = devId;

    // 2. Identity Seed & Ed25519 KeyPair
    final storedIdentitySeed = SettingsStore.syncIdentityPrivateKey;
    List<int> identitySeed;
    if (storedIdentitySeed.isNotEmpty) {
      try {
        identitySeed = decodeBase64Url(storedIdentitySeed);
      } catch (_) {
        identitySeed = _generateRandomBytes(32);
      }
    } else {
      identitySeed = _generateRandomBytes(32);
      SettingsStore.syncIdentityPrivateKey = base64UrlNoPad(identitySeed);
    }
    _identitySeed = identitySeed;
    _identitySigningKeyPair = await _ed25519.newKeyPairFromSeed(identitySeed);
    _identityPublicKey = await _identitySigningKeyPair!.extractPublicKey();

    // 3. Identity X25519 KeyPair
    final idXSeed = crypto_pkg.sha256.convert([...identitySeed, 0x02]).bytes;
    _identityX25519KeyPair = await _x25519.newKeyPairFromSeed(idXSeed);
    _identityX25519PublicKey = await _identityX25519KeyPair!.extractPublicKey();

    // 4. Account ID (32 bytes)
    final storedAccId = SettingsStore.syncAccountId;
    if (storedAccId.isNotEmpty) {
      try {
        _accountId = decodeBase64Url(storedAccId);
      } catch (_) {
        _accountId = null;
      }
    }
    if (_accountId == null || _accountId!.length != 32) {
      // Derive 32-byte account ID from identity public key
      _accountId = crypto_pkg.sha256.convert(_identityPublicKey!.bytes).bytes;
      SettingsStore.syncAccountId = base64UrlNoPad(_accountId!);
    }

    // 5. Ed25519 Device KeyPair
    final storedSeed = SettingsStore.syncDevicePrivateKey;
    List<int> seedBytes;
    if (storedSeed.isNotEmpty) {
      try {
        seedBytes = decodeBase64Url(storedSeed);
      } catch (_) {
        seedBytes = _generateRandomBytes(32);
      }
    } else {
      seedBytes = _generateRandomBytes(32);
      SettingsStore.syncDevicePrivateKey = base64UrlNoPad(seedBytes);
    }

    _deviceSigningKeyPair = await _ed25519.newKeyPairFromSeed(seedBytes);
    _devicePublicKey = await _deviceSigningKeyPair!.extractPublicKey();

    // 6. Device X25519 KeyPair
    final devXSeed = crypto_pkg.sha256.convert([...seedBytes, 0x01]).bytes;
    _deviceX25519KeyPair = await _x25519.newKeyPairFromSeed(devXSeed);
    _deviceX25519PublicKey = await _deviceX25519KeyPair!.extractPublicKey();
  }

  /// Generates a brand new device session (fresh UUID and Ed25519/X25519 keypairs)
  /// for this physical device while keeping account credentials intact.
  ///
  /// This ensures that restoring an account from a recovery file always provisions
  /// a distinct, unique device session on the sync server.
  Future<void> generateNewDeviceSession() async {
    final newDeviceId = _uuid.v4();
    final newSeedBytes = _generateRandomBytes(32);

    SettingsStore.syncDeviceId = newDeviceId;
    SettingsStore.syncDevicePrivateKey = base64UrlNoPad(newSeedBytes);

    _deviceId = newDeviceId;
    _deviceSigningKeyPair = await _ed25519.newKeyPairFromSeed(newSeedBytes);
    _devicePublicKey = await _deviceSigningKeyPair!.extractPublicKey();

    final devXSeed = crypto_pkg.sha256.convert([...newSeedBytes, 0x01]).bytes;
    _deviceX25519KeyPair = await _x25519.newKeyPairFromSeed(devXSeed);
    _deviceX25519PublicKey = await _deviceX25519KeyPair!.extractPublicKey();
  }

  static List<int> _generateRandomBytes(int length) {
    final rnd = Random.secure();
    return List<int>.generate(length, (_) => rnd.nextInt(256));
  }

  String get deviceId {
    if (_deviceId != null && _deviceId!.isNotEmpty) return _deviceId!;
    final stored = SettingsStore.syncDeviceId;
    if (stored.isNotEmpty) {
      _deviceId = stored;
      return stored;
    }
    final generated = _uuid.v4();
    _deviceId = generated;
    SettingsStore.syncDeviceId = generated;
    return generated;
  }

  List<int> get accountId =>
      _accountId ?? decodeBase64Url(SettingsStore.syncAccountId);

  String get accountIdBase64Url => base64UrlNoPad(accountId);

  Future<SimplePublicKey> get devicePublicKey async {
    if (_devicePublicKey != null) return _devicePublicKey!;
    await init();
    return _devicePublicKey!;
  }

  Future<String> get devicePublicKeyBase64Url async {
    final pub = await devicePublicKey;
    return base64UrlNoPad(pub.bytes);
  }

  Future<SimplePublicKey> get identityPublicKey async {
    if (_identityPublicKey != null) return _identityPublicKey!;
    await init();
    return _identityPublicKey!;
  }

  Future<String> get identityPublicKeyBase64Url async {
    final pub = await identityPublicKey;
    return base64UrlNoPad(pub.bytes);
  }

  /// Base64url representation of the identity private key (seed).
  String get identityPrivateKeyBase64Url =>
      _identitySeed != null
          ? base64UrlNoPad(_identitySeed!)
          : SettingsStore.syncIdentityPrivateKey;

  Future<String> get identityX25519PublicKeyBase64Url async {
    if (_identityX25519PublicKey == null) await init();
    return base64UrlNoPad(_identityX25519PublicKey!.bytes);
  }

  Future<String> get deviceX25519PublicKeyBase64Url async {
    if (_deviceX25519PublicKey == null) await init();
    return base64UrlNoPad(_deviceX25519PublicKey!.bytes);
  }

  /// Produce NPSSv1 canonical headers signed with either identity or device private key.
  ///
  /// Preimage format:
  /// `NPSSv1\n{METHOD}\n{PATH}\n{QUERY}\n{TIMESTAMP}\n{NONCE}\n{HEX(SHA256(BODY))}`
  Future<Map<String, String>> signHeaders({
    required String method,
    required String path,
    required List<int> bodyBytes,
    String query = '',
    bool isIdentity = false,
    SimpleKeyPair? overrideKeyPair,
  }) async {
    if (_deviceSigningKeyPair == null || _identitySigningKeyPair == null) {
      await init();
    }

    final keyPair = overrideKeyPair ??
        (isIdentity ? _identitySigningKeyPair! : _deviceSigningKeyPair!);
    final nowUnix = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
    final nonceBytes = _generateRandomBytes(16);
    final nonceB64u = base64UrlNoPad(nonceBytes);
    final bodyDigestHex = sha256Hex(bodyBytes);

    final canonical =
        'NPSSv1\n$method\n$path\n$query\n$nowUnix\n$nonceB64u\n$bodyDigestHex';

    final sigResult = await _ed25519.sign(
      utf8.encode(canonical),
      keyPair: keyPair,
    );
    final sigB64u = base64UrlNoPad(sigResult.bytes);

    final headers = <String, String>{
      'x-nexxpass-protocol': '1',
      'x-nexxpass-timestamp': nowUnix.toString(),
      'x-nexxpass-nonce': nonceB64u,
      'x-nexxpass-signature': sigB64u,
      'content-type': 'application/json',
    };

    if (path != '/v1/accounts') {
      headers['x-nexxpass-account'] = accountIdBase64Url;
      if (isIdentity) {
        headers['x-nexxpass-key'] = 'identity';
      } else {
        headers['x-nexxpass-key'] = 'device';
        headers['x-nexxpass-device'] = deviceId;
      }
    }

    return headers;
  }

  /// Encrypts pairing payload with a 6-digit numeric PIN using PBKDF2 + AES-GCM.
  static Future<String> encryptPairingPayload({
    required String pin,
    required String deviceId,
    required Map<String, dynamic> payload,
  }) async {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: 10000,
      bits: 256,
    );
    final salt = utf8.encode(deviceId);
    final secretKey = await pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode(pin.trim())),
      nonce: salt,
    );

    final cipher = AesGcm.with256bits();
    final clearBytes = utf8.encode(jsonEncode(payload));
    final secretBox = await cipher.encrypt(
      clearBytes,
      secretKey: secretKey,
    );

    // Format: nonce.mac.ciphertext (all base64url encoded without padding)
    final nonceStr = base64UrlNoPad(secretBox.nonce);
    final macStr = base64UrlNoPad(secretBox.mac.bytes);
    final cipherStr = base64UrlNoPad(secretBox.cipherText);
    return '$nonceStr.$macStr.$cipherStr';
  }

  /// Decrypts pairing payload using the entered 6-digit PIN and deviceId.
  static Future<Map<String, dynamic>> decryptPairingPayload({
    required String pin,
    required String deviceId,
    required String encryptedString,
  }) async {
    final parts = encryptedString.trim().split('.');
    if (parts.length != 3) {
      throw const FormatException('Invalid encrypted pairing payload format');
    }

    final nonce = decodeBase64Url(parts[0]);
    final macBytes = decodeBase64Url(parts[1]);
    final cipherText = decodeBase64Url(parts[2]);

    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: 10000,
      bits: 256,
    );
    final salt = utf8.encode(deviceId);
    final secretKey = await pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode(pin.trim())),
      nonce: salt,
    );

    final cipher = AesGcm.with256bits();
    final secretBox = SecretBox(
      cipherText,
      nonce: nonce,
      mac: Mac(macBytes),
    );

    final clearBytes = await cipher.decrypt(
      secretBox,
      secretKey: secretKey,
    );

    final decodedJson = jsonDecode(utf8.decode(clearBytes));
    return decodedJson as Map<String, dynamic>;
  }

  /// Asymmetrically encrypts pairing payload directly to the new device's X25519 public key.
  ///
  /// No PIN required! Zero-Knowledge Diffie-Hellman + AES-256-GCM.
  /// Format: `x25519.{ephemeral_pub}.{nonce}.{mac}.{ciphertext}`
  static Future<String> encryptPairingPayloadWithPublicKey({
    required String remoteX25519PubB64u,
    required Map<String, dynamic> payload,
  }) async {
    final remotePubBytes = decodeBase64Url(remoteX25519PubB64u);
    final remotePublicKey =
        SimplePublicKey(remotePubBytes, type: KeyPairType.x25519);

    final ephemeralKeyPair = await _x25519.newKeyPair();
    final ephemeralPublicKey = await ephemeralKeyPair.extractPublicKey();

    final sharedSecret = await _x25519.sharedSecretKey(
      keyPair: ephemeralKeyPair,
      remotePublicKey: remotePublicKey,
    );
    final sharedSecretBytes = await sharedSecret.extractBytes();
    final derivedKeyBytes = crypto_pkg.sha256.convert([
      ...sharedSecretBytes,
      ...utf8.encode('NexxPass/DirectPairing/v1'),
    ]).bytes;

    final cipher = AesGcm.with256bits();
    final clearBytes = utf8.encode(jsonEncode(payload));
    final secretBox = await cipher.encrypt(
      clearBytes,
      secretKey: SecretKey(derivedKeyBytes),
    );

    final ephemStr = base64UrlNoPad(ephemeralPublicKey.bytes);
    final nonceStr = base64UrlNoPad(secretBox.nonce);
    final macStr = base64UrlNoPad(secretBox.mac.bytes);
    final cipherStr = base64UrlNoPad(secretBox.cipherText);
    return 'x25519.$ephemStr.$nonceStr.$macStr.$cipherStr';
  }

  /// Decrypts a direct pairing payload using the local device's X25519 private key.
  Future<Map<String, dynamic>> decryptPairingPayloadWithPrivateKey(
    String encryptedString,
  ) async {
    if (_deviceX25519KeyPair == null) await init();

    final parts = encryptedString.trim().split('.');
    if (parts.length != 5 || parts[0] != 'x25519') {
      throw const FormatException('Invalid direct pairing payload format');
    }

    final ephemBytes = decodeBase64Url(parts[1]);
    final nonce = decodeBase64Url(parts[2]);
    final macBytes = decodeBase64Url(parts[3]);
    final cipherText = decodeBase64Url(parts[4]);

    final remotePublicKey =
        SimplePublicKey(ephemBytes, type: KeyPairType.x25519);
    final sharedSecret = await _x25519.sharedSecretKey(
      keyPair: _deviceX25519KeyPair!,
      remotePublicKey: remotePublicKey,
    );
    final sharedSecretBytes = await sharedSecret.extractBytes();
    final derivedKeyBytes = crypto_pkg.sha256.convert([
      ...sharedSecretBytes,
      ...utf8.encode('NexxPass/DirectPairing/v1'),
    ]).bytes;

    final cipher = AesGcm.with256bits();
    final secretBox = SecretBox(
      cipherText,
      nonce: nonce,
      mac: Mac(macBytes),
    );

    final clearBytes = await cipher.decrypt(
      secretBox,
      secretKey: SecretKey(derivedKeyBytes),
    );

    final decodedJson = jsonDecode(utf8.decode(clearBytes));
    return decodedJson as Map<String, dynamic>;
  }

  /// Derives the 32-byte sync encryption key K_v for the given key version deterministically.
  List<int> getSyncKey({int keyVersion = 1}) {
    final seed = _identitySeed ?? decodeBase64Url(SettingsStore.syncIdentityPrivateKey);
    final hmac = crypto_pkg.Hmac(crypto_pkg.sha256, utf8.encode('NexxPass/SyncKey/v1:$keyVersion'));
    return hmac.convert(seed).bytes;
  }

  /// Encrypts an item's plaintext JSON into an NPSSv1 encrypted item envelope (§10).
  ///
  /// Structure:
  /// - Envelope: `nonce(24) || ciphertext(padded_len) || mac(16)`
  /// - Plaintext: `u32le(json_len) || json_bytes || 0x00 padding`
  /// - Padded len: `max(512, ((4 + json_len + 255) ~/ 256) * 256)`
  /// - AAD: `"NexxPass/SyncBlob/v1" || account_id_32 || item_uuid_16 || u32be(newItemVersion) || u32be(keyVersion)`
  /// - Algorithm: XChaCha20-Poly1305
  Future<String> encryptItemBlob({
    required List<int> jsonBytes,
    required String itemId,
    required int newItemVersion,
    int keyVersion = 1,
  }) async {
    final jsonLen = jsonBytes.length;
    final unpadded = 4 + jsonLen;
    final paddedLen = max(512, ((unpadded + 255) ~/ 256) * 256);

    final plaintext = Uint8List(paddedLen);
    final bdata = ByteData.sublistView(plaintext);
    bdata.setUint32(0, jsonLen, Endian.little);
    plaintext.setRange(4, 4 + jsonLen, jsonBytes);

    final aad = BytesBuilder(copy: false);
    aad.add(utf8.encode('NexxPass/SyncBlob/v1'));
    aad.add(accountId);
    aad.add(uuidToBytes(itemId));
    final versionBytes = ByteData(8);
    versionBytes.setUint32(0, newItemVersion, Endian.big);
    versionBytes.setUint32(4, keyVersion, Endian.big);
    aad.add(versionBytes.buffer.asUint8List());

    final nonce = _generateRandomBytes(24);
    final keyBytes = getSyncKey(keyVersion: keyVersion);
    final secretKey = SecretKey(keyBytes);

    final algorithm = Xchacha20.poly1305Aead();
    final secretBox = await algorithm.encrypt(
      plaintext,
      secretKey: secretKey,
      nonce: nonce,
      aad: aad.toBytes(),
    );

    final envelope = BytesBuilder(copy: false);
    envelope.add(secretBox.nonce);
    envelope.add(secretBox.cipherText);
    envelope.add(secretBox.mac.bytes);

    return base64UrlNoPad(envelope.toBytes());
  }

  /// Decrypts an NPSSv1 encrypted item envelope (§10).
  ///
  /// Verifies AAD and Poly1305 MAC, extracts json_bytes, and decodes UTF-8 JSON.
  Future<String> decryptItemBlob({
    required String envelopeB64u,
    required String itemId,
    required int version,
    int keyVersion = 1,
  }) async {
    final envelope = decodeBase64Url(envelopeB64u);
    if (envelope.length < 552) {
      throw FormatException('Decoded envelope too short: ${envelope.length} < 552');
    }

    final nonce = envelope.sublist(0, 24);
    final cipherTextWithTag = envelope.sublist(24);
    final cipherText = cipherTextWithTag.sublist(0, cipherTextWithTag.length - 16);
    final macBytes = cipherTextWithTag.sublist(cipherTextWithTag.length - 16);

    final aad = BytesBuilder(copy: false);
    aad.add(utf8.encode('NexxPass/SyncBlob/v1'));
    aad.add(accountId);
    aad.add(uuidToBytes(itemId));
    final versionBytes = ByteData(8);
    versionBytes.setUint32(0, version, Endian.big);
    versionBytes.setUint32(4, keyVersion, Endian.big);
    aad.add(versionBytes.buffer.asUint8List());

    final keyBytes = getSyncKey(keyVersion: keyVersion);
    final secretKey = SecretKey(keyBytes);

    final algorithm = Xchacha20.poly1305Aead();
    final secretBox = SecretBox(
      cipherText,
      nonce: nonce,
      mac: Mac(macBytes),
    );

    final decrypted = await algorithm.decrypt(
      secretBox,
      secretKey: secretKey,
      aad: aad.toBytes(),
    );

    final bdata = ByteData.sublistView(Uint8List.fromList(decrypted));
    final jsonLen = bdata.getUint32(0, Endian.little);
    if (4 + jsonLen > decrypted.length) {
      throw FormatException('Invalid jsonLen: $jsonLen exceeds plaintext length');
    }

    final jsonBytes = decrypted.sublist(4, 4 + jsonLen);
    return utf8.decode(jsonBytes);
  }
}
