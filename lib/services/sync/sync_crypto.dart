import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto_pkg;
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';

import 'sync_lease.dart';
import 'sync_protocol_error.dart';

import 'package:uuid/uuid.dart';

import '../../core/constants/settings_store.dart';
import '../../core/rust_api.dart' as rust;

/// Cryptographic helper for the NexxPass Zero-Knowledge Sync Protocol (NPSSv1).
///
/// Implements Ed25519 canonical request signing, X25519 key derivation for
/// pairing ceremonies, and persistent device and identity keypair management.
class SyncCrypto {
  static final SyncCrypto instance = SyncCrypto._();
  SyncCrypto._();

  /// The account's current sync key version, as held in the keyring (1
  /// until a rotation completes). [getSyncKey] serves this version and,
  /// during a rotation, [pendingKeyVersion]; any other is refused instead
  /// of returning the wrong key.
  static int get activeKeyVersion => SettingsStore.syncVaultKeyVersion;

  /// The rotation target key version this device holds, if a rotation is
  /// under way.
  static int? get pendingKeyVersion => SettingsStore.syncPendingKeyVersion;

  /// The version new blobs are encrypted with: the rotation target while
  /// one is held (so every edit also moves the sweep forward), otherwise
  /// the active version.
  static int get writeKeyVersion => pendingKeyVersion ?? activeKeyVersion;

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
  List<int>? _deviceSeed;

  @visibleForTesting
  Future<String> Function({
    required String itemId,
    required int newItemVersion,
    required int keyVersion,
  })?
  recordBlobEncryptorOverride;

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
    if (clean.length == 32 && RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(clean)) {
      final result = Uint8List(16);
      for (var i = 0; i < 16; i++) {
        result[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
      }
      return result;
    }
    // Fallback: derive 16 deterministic bytes from the UUID string
    return Uint8List.fromList(
      crypto_pkg.sha256.convert(utf8.encode(uuid)).bytes.sublist(0, 16),
    );
  }

  /// Returns lower-case hex string of SHA-256 digest.
  static String sha256Hex(List<int> bytes) {
    return crypto_pkg.sha256.convert(bytes).toString();
  }

  /// Client-generated MAC over `(seq, checkpoint digest)` used as optional
  /// adversarial protection for checkpoint verification.
  static String checkpointMac({
    required int seq,
    required String digestHex,
    required List<int> syncKey,
  }) {
    if (digestHex.length != 32) {
      throw const FormatException('Checkpoint digest must be 32 hex chars.');
    }
    final digestBytes = <int>[];
    for (var i = 0; i < digestHex.length; i += 2) {
      digestBytes.add(int.parse(digestHex.substring(i, i + 2), radix: 16));
    }
    final seqBytes = ByteData(8);
    seqBytes.setUint64(0, seq, Endian.big);
    final builder = BytesBuilder(copy: false)
      ..add(utf8.encode('NexxPass/CheckpointMac/v1'))
      ..add(seqBytes.buffer.asUint8List())
      ..add(digestBytes);
    final hmac = crypto_pkg.Hmac(
      crypto_pkg.sha256,
      syncKey,
    ).convert(builder.toBytes());
    return base64UrlNoPad(hmac.bytes);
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
  ///
  /// When [persistToVault] is `false` (used on [LinkAccountScreen] before a local
  /// vault exists), the Ed25519 / X25519 keys are generated and held in memory
  /// so the pairing QR code always contains valid public keys. Call
  /// [persistPairingKeysToVault] once the local vault is created/unlocked.
  Future<void> init({bool persistToVault = true}) async {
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
        if (identitySeed.length != 32) {
          throw StateError(
            'Stored identity seed is invalid length: ${identitySeed.length}',
          );
        }
      } catch (e) {
        throw StateError('Stored sync identity private key is corrupted: $e');
      }
    } else if (!persistToVault &&
        _identitySeed != null &&
        _identitySeed!.length == 32) {
      identitySeed = _identitySeed!;
    } else {
      identitySeed = _generateRandomBytes(32);
      if (persistToVault) {
        final ok = await SettingsStore.setSyncIdentityPrivateKeySecure(
          base64UrlNoPad(identitySeed),
        );
        if (!ok) {
          throw StateError(
            'Failed to persist sync identity private key to secure storage',
          );
        }
      }
    }
    _identitySeed = identitySeed;
    _identitySigningKeyPair = await _ed25519.newKeyPairFromSeed(identitySeed);
    _identityPublicKey = await _identitySigningKeyPair!.extractPublicKey();

    // 3. Identity X25519 KeyPair
    final idXSeed = crypto_pkg.sha256.convert([...identitySeed, 0x02]).bytes;
    _identityX25519KeyPair = await _x25519.newKeyPairFromSeed(idXSeed);
    _identityX25519PublicKey = await _identityX25519KeyPair!.extractPublicKey();

    // 4. Account ID (32 bytes) - Decoupled from identity key (§6)
    final storedAccId = SettingsStore.syncAccountId;
    if (storedAccId.isNotEmpty) {
      try {
        final decoded = decodeBase64Url(storedAccId);
        if (decoded.length != 32) {
          throw StateError(
            'Stored sync account ID is invalid length: ${decoded.length}',
          );
        }
        _accountId = decoded;
      } catch (e) {
        throw StateError('Stored sync account ID is corrupted: $e');
      }
    } else if (!persistToVault &&
        _accountId != null &&
        _accountId!.length == 32) {
      // Keep the in-memory placeholder account ID until pairing completes.
    } else {
      // Generate 32 CSPRNG bytes for account ID (independent of identity public key)
      final accountSeed = _generateRandomBytes(32);
      _accountId = accountSeed;
      if (persistToVault) {
        SettingsStore.syncAccountId = base64UrlNoPad(_accountId!);
      }
    }

    // 5. Ed25519 Device KeyPair
    final storedSeed = SettingsStore.syncDevicePrivateKey;
    List<int> seedBytes;
    if (storedSeed.isNotEmpty) {
      try {
        seedBytes = decodeBase64Url(storedSeed);
        if (seedBytes.length != 32) {
          throw StateError(
            'Stored device seed is invalid length: ${seedBytes.length}',
          );
        }
      } catch (e) {
        throw StateError('Stored sync device private key is corrupted: $e');
      }
    } else if (!persistToVault &&
        _deviceSeed != null &&
        _deviceSeed!.length == 32) {
      seedBytes = _deviceSeed!;
    } else {
      seedBytes = _generateRandomBytes(32);
      if (persistToVault) {
        final ok = await SettingsStore.setSyncDevicePrivateKeySecure(
          base64UrlNoPad(seedBytes),
        );
        if (!ok) {
          throw StateError(
            'Failed to persist sync device private key to secure storage',
          );
        }
      }
    }
    _deviceSeed = seedBytes;

    _deviceSigningKeyPair = await _ed25519.newKeyPairFromSeed(seedBytes);
    _devicePublicKey = await _deviceSigningKeyPair!.extractPublicKey();

    // 6. Device X25519 KeyPair
    final devXSeed = crypto_pkg.sha256.convert([...seedBytes, 0x01]).bytes;
    _deviceX25519KeyPair = await _x25519.newKeyPairFromSeed(devXSeed);
    _deviceX25519PublicKey = await _deviceX25519KeyPair!.extractPublicKey();

    if (!persistToVault) return;

    // 7. Vault Key K_v (32 bytes) - Pre-initialize and persist fail-closed
    final storedVaultKey = SettingsStore.syncVaultKey;
    if (storedVaultKey.isNotEmpty) {
      try {
        final keyBytes = decodeBase64Url(storedVaultKey);
        if (keyBytes.length != 32) {
          throw StateError(
            'Stored sync vault key is invalid length: ${keyBytes.length}',
          );
        }
      } catch (e) {
        if (e is StateError) rethrow;
        throw StateError('Stored sync vault key is corrupted: $e');
      }
    } else if (!SettingsStore.syncRegisteredOnServer) {
      final freshKey = _generateRandomBytes(32);
      final ok = await SettingsStore.setSyncVaultKeySecure(
        base64UrlNoPad(freshKey),
      );
      if (!ok) {
        throw StateError('Failed to persist sync vault key to secure storage');
      }
    }
  }

  /// Persists in-memory pairing identity/device seeds into the newly unlocked vault.
  Future<void> persistPairingKeysToVault() async {
    if (_identitySeed != null && SettingsStore.syncIdentityPrivateKey.isEmpty) {
      await SettingsStore.setSyncIdentityPrivateKeySecure(
        base64UrlNoPad(_identitySeed!),
      );
    }
    if (_deviceSeed != null && SettingsStore.syncDevicePrivateKey.isEmpty) {
      await SettingsStore.setSyncDevicePrivateKeySecure(
        base64UrlNoPad(_deviceSeed!),
      );
    }
  }

  /// Clears in-memory keys, KeyPairs, and seeds when the vault is locked or account switches.
  void clearMemoryCaches() {
    if (_identitySeed != null) {
      for (var i = 0; i < _identitySeed!.length; i++) {
        _identitySeed![i] = 0;
      }
      _identitySeed = null;
    }
    _identitySigningKeyPair = null;
    _identityPublicKey = null;
    _identityX25519KeyPair = null;
    _identityX25519PublicKey = null;
    _deviceSigningKeyPair = null;
    _devicePublicKey = null;
    _deviceX25519KeyPair = null;
    _deviceX25519PublicKey = null;
    _accountId = null;
    _deviceId = null;
  }

  /// Returns true if cryptographic signing or identity keys are currently resident in memory.
  bool get hasCachedKeys =>
      _identitySigningKeyPair != null ||
      _identitySeed != null ||
      _deviceSigningKeyPair != null;

  /// Generates a brand new device session (fresh UUID and Ed25519/X25519 keypairs)
  /// for this physical device while keeping account credentials intact.
  ///
  /// This ensures that restoring an account from a recovery file always provisions
  /// a distinct, unique device session on the sync server.
  Future<void> generateNewDeviceSession() async {
    final newDeviceId = _uuid.v4();
    final newSeedBytes = _generateRandomBytes(32);

    SettingsStore.syncDeviceId = newDeviceId;
    final ok = await SettingsStore.setSyncDevicePrivateKeySecure(
      base64UrlNoPad(newSeedBytes),
    );
    if (!ok) {
      throw StateError(
        'Failed to persist fresh device session key to secure storage',
      );
    }

    _deviceId = newDeviceId;
    _deviceSigningKeyPair = await _ed25519.newKeyPairFromSeed(newSeedBytes);
    _devicePublicKey = await _deviceSigningKeyPair!.extractPublicKey();

    final devXSeed = crypto_pkg.sha256.convert([...newSeedBytes, 0x01]).bytes;
    _deviceX25519KeyPair = await _x25519.newKeyPairFromSeed(devXSeed);
    _deviceX25519PublicKey = await _deviceX25519KeyPair!.extractPublicKey();
  }

  /// A fresh 32-byte sync key (CSPRNG), for a key rotation.
  static List<int> generateSyncKey() => _generateRandomBytes(32);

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
  String get identityPrivateKeyBase64Url => _identitySeed != null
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

    final keyPair =
        overrideKeyPair ??
        (isIdentity ? _identitySigningKeyPair! : _deviceSigningKeyPair!);
    // Server time, if this device's clock is off (see SyncLease).
    final nowUnix = SyncLease.signingTimestamp();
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

  /// Signs an account-authorized deletion so clients can reject forged server
  /// tombstones even if the sync service or its database is compromised.
  Future<String> signDeleteProof({
    required String itemId,
    required int baseVersion,
  }) async {
    if (baseVersion < 0) {
      throw ArgumentError.value(baseVersion, 'baseVersion');
    }
    if (_identitySigningKeyPair == null) await init();
    final message = _deleteProofMessage(
      itemId: itemId,
      baseVersion: baseVersion,
      version: baseVersion + 1,
    );
    final signature = await _ed25519.sign(
      message,
      keyPair: _identitySigningKeyPair!,
    );
    return base64UrlNoPad(signature.bytes);
  }

  /// Verifies the account signature on a server-provided tombstone.
  Future<bool> verifyDeleteProof({
    required String itemId,
    required int version,
    required String proof,
  }) async {
    if (version <= 0) return false;
    late final Uint8List signatureBytes;
    try {
      signatureBytes = decodeBase64Url(proof);
    } on FormatException {
      return false;
    }
    if (signatureBytes.length != 64) return false;
    return _ed25519.verify(
      _deleteProofMessage(
        itemId: itemId,
        baseVersion: version - 1,
        version: version,
      ),
      signature: Signature(signatureBytes, publicKey: await identityPublicKey),
    );
  }

  List<int> _deleteProofMessage({
    required String itemId,
    required int baseVersion,
    required int version,
  }) => utf8.encode(
    'NexxPass/Tombstone/v1\n'
    '$accountIdBase64Url\n'
    '$itemId\n'
    '$baseVersion\n'
    '$version',
  );

  /// Computes the 6-digit Short Authentication String (SAS) pairing verification code
  /// per Protocol v1 (§14):
  ///
  /// ```
  /// h = SHA-256("NexxPass/PairCode/v1" || pairing_id_16 || account_id_32
  ///            || device_id_16 || device_ed25519_pub_32 || device_x25519_pub_32)
  /// code = (u64be(h[0..8]) mod 1_000_000), displayed as exactly 6 digits
  /// ```
  static String computePairingVerificationCode({
    required String pairingId,
    required List<int> accountId,
    required String deviceId,
    required List<int> deviceEd25519Pub,
    required List<int> deviceX25519Pub,
  }) {
    final bb = BytesBuilder(copy: false);
    bb.add(utf8.encode('NexxPass/PairCode/v1'));
    bb.add(uuidToBytes(pairingId));
    bb.add(accountId);
    bb.add(uuidToBytes(deviceId));
    bb.add(deviceEd25519Pub);
    bb.add(deviceX25519Pub);

    final digest = crypto_pkg.sha256.convert(bb.toBytes()).bytes;
    final hex8 = digest
        .take(8)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    final val = BigInt.parse(hex8, radix: 16);
    final code = (val % BigInt.from(1000000)).toInt();
    return code.toString().padLeft(6, '0');
  }

  /// Bytes in a pairing secret ([newPairingSecret]).
  static const int pairingSecretLength = 32;

  /// Tests that act as the device on the other side of a QR set this, since
  /// they cannot read the QR a screen draws.
  @visibleForTesting
  static List<int>? pairingSecretForTesting;

  /// A fresh secret for one pairing QR code (`ps=` in `pair-request` and
  /// `pair-invite`). It travels only through the camera, never to the
  /// server, and keys the relay payload ([encryptPairingPayloadWithPublicKey]),
  /// so only a device that saw the QR can write a payload the other accepts:
  /// the server, which relays the payload and sees both devices' public keys,
  /// cannot forge or alter one.
  static List<int> newPairingSecret() {
    final fixed = pairingSecretForTesting;
    if (fixed != null) return List<int>.of(fixed);
    final rnd = Random.secure();
    return List<int>.generate(pairingSecretLength, (_) => rnd.nextInt(256));
  }

  /// Reads the `ps=` value of a pairing QR, or null when it is missing or
  /// malformed (a QR from a NexxPass without pairing secrets).
  static List<int>? pairingSecretFromQr(String? value) {
    if (value == null || value.isEmpty) return null;
    try {
      final bytes = decodeBase64Url(value);
      return bytes.length == pairingSecretLength ? bytes : null;
    } on FormatException {
      return null;
    }
  }

  /// The new device's proof that it saw an invite QR: HMAC-SHA256 keyed by
  /// the QR's pairing secret over "NexxPass/PairInvite/v1" || invite_id_16 ||
  /// account_id_32 || device_id_16 || device_ed25519_pub_32 ||
  /// device_x25519_pub_32. It travels in the pairing request; the inviting
  /// device recomputes it ([inviteProofMatches]) and refuses keys without
  /// it, so the server cannot swap in keys of its own and receive the wrap.
  static List<int> inviteProof({
    required List<int> pairingSecret,
    required String inviteId,
    required List<int> accountId,
    required String deviceId,
    required List<int> deviceEd25519Pub,
    required List<int> deviceX25519Pub,
  }) {
    if (pairingSecret.length != pairingSecretLength) {
      throw ArgumentError('A pairing secret is $pairingSecretLength bytes.');
    }
    final msg = BytesBuilder(copy: false)
      ..add(utf8.encode('NexxPass/PairInvite/v1'))
      ..add(uuidToBytes(inviteId))
      ..add(accountId)
      ..add(uuidToBytes(deviceId))
      ..add(deviceEd25519Pub)
      ..add(deviceX25519Pub);
    return crypto_pkg.Hmac(
      crypto_pkg.sha256,
      pairingSecret,
    ).convert(msg.toBytes()).bytes;
  }

  /// Whether [proofB64u] is the [inviteProof] for these keys, compared in
  /// constant time. A missing or malformed proof never matches.
  static bool inviteProofMatches({
    required String? proofB64u,
    required List<int> pairingSecret,
    required String inviteId,
    required List<int> accountId,
    required String deviceId,
    required List<int> deviceEd25519Pub,
    required List<int> deviceX25519Pub,
  }) {
    if (proofB64u == null || proofB64u.isEmpty) return false;
    final List<int> given;
    try {
      given = decodeBase64Url(proofB64u);
    } on FormatException {
      return false;
    }
    final expected = inviteProof(
      pairingSecret: pairingSecret,
      inviteId: inviteId,
      accountId: accountId,
      deviceId: deviceId,
      deviceEd25519Pub: deviceEd25519Pub,
      deviceX25519Pub: deviceX25519Pub,
    );
    if (given.length != expected.length) return false;
    var diff = 0;
    for (var i = 0; i < expected.length; i++) {
      diff |= given[i] ^ expected[i];
    }
    return diff == 0;
  }

  static const String _pairingRelayPrefix = 'x25519s';

  /// Whether [encrypted] is a relay payload from a NexxPass without pairing
  /// secrets, which is refused (it cannot be authenticated).
  static bool isOutdatedPairingPayload(String encrypted) =>
      encrypted.trim().startsWith('x25519.');

  static List<int> _pairingRelayKey(List<int> shared, List<int> secret) {
    if (secret.length != pairingSecretLength) {
      throw ArgumentError('A pairing secret is $pairingSecretLength bytes.');
    }
    return crypto_pkg.sha256.convert([
      ...utf8.encode('NexxPass/DirectPairing/v2'),
      ...shared,
      ...secret,
    ]).bytes;
  }

  static List<int> _pairingRelayAad(String pairingId, String deviceId) {
    final aad = BytesBuilder(copy: false);
    aad.add(utf8.encode('NexxPass/PairingRelay/v2'));
    aad.add(uuidToBytes(pairingId));
    aad.add(uuidToBytes(deviceId));
    return aad.toBytes();
  }

  /// Encrypts a pairing relay payload to the new device's X25519 public key
  /// and to [pairingSecret], the secret from the pairing QR (§14).
  ///
  /// Key = SHA-256("NexxPass/DirectPairing/v2" || ECDH(ephemeral, device) ||
  /// pairing secret); AES-256-GCM with AAD = "NexxPass/PairingRelay/v2" ||
  /// pairing_id_16 || device_id_16. Without the secret, the key cannot be
  /// derived, so a decrypted payload came from a device that saw the QR.
  /// Format: `x25519s.{pairing_id}.{ephemeral_pub}.{nonce}.{mac}.{ciphertext}`
  static Future<String> encryptPairingPayloadWithPublicKey({
    required String remoteX25519PubB64u,
    required Map<String, dynamic> payload,
    required String pairingId,
    required String deviceId,
    required List<int> pairingSecret,
  }) async {
    final remotePublicKey = SimplePublicKey(
      decodeBase64Url(remoteX25519PubB64u),
      type: KeyPairType.x25519,
    );
    final ephemeralKeyPair = await _x25519.newKeyPair();
    final ephemeralPublicKey = await ephemeralKeyPair.extractPublicKey();
    final sharedSecret = await _x25519.sharedSecretKey(
      keyPair: ephemeralKeyPair,
      remotePublicKey: remotePublicKey,
    );
    final key = _pairingRelayKey(
      await sharedSecret.extractBytes(),
      pairingSecret,
    );
    final secretBox = await AesGcm.with256bits().encrypt(
      utf8.encode(jsonEncode(payload)),
      secretKey: SecretKey(key),
      aad: _pairingRelayAad(pairingId, deviceId),
    );
    return [
      _pairingRelayPrefix,
      pairingId,
      base64UrlNoPad(ephemeralPublicKey.bytes),
      base64UrlNoPad(secretBox.nonce),
      base64UrlNoPad(secretBox.mac.bytes),
      base64UrlNoPad(secretBox.cipherText),
    ].join('.');
  }

  /// Decrypts a pairing relay payload with this device's X25519 private key
  /// and [pairingSecret]. Throws when the payload was not made with the
  /// secret (forged, altered, or from a NexxPass without pairing secrets).
  Future<Map<String, dynamic>> decryptPairingPayloadWithPrivateKey({
    required String encryptedString,
    required String deviceId,
    required List<int> pairingSecret,
  }) async {
    if (_deviceX25519KeyPair == null) await init();

    final parts = encryptedString.trim().split('.');
    if (parts.length != 6 || parts[0] != _pairingRelayPrefix) {
      throw const FormatException('Invalid pairing payload format');
    }

    final pairingId = parts[1];
    final sharedSecret = await _x25519.sharedSecretKey(
      keyPair: _deviceX25519KeyPair!,
      remotePublicKey: SimplePublicKey(
        decodeBase64Url(parts[2]),
        type: KeyPairType.x25519,
      ),
    );
    final key = _pairingRelayKey(
      await sharedSecret.extractBytes(),
      pairingSecret,
    );
    final clearBytes = await AesGcm.with256bits().decrypt(
      SecretBox(
        decodeBase64Url(parts[5]),
        nonce: decodeBase64Url(parts[3]),
        mac: Mac(decodeBase64Url(parts[4])),
      ),
      secretKey: SecretKey(key),
      aad: _pairingRelayAad(pairingId, deviceId),
    );

    final decodedJson =
        jsonDecode(utf8.decode(clearBytes)) as Map<String, dynamic>;
    decodedJson['pairing_id'] = pairingId;
    return decodedJson;
  }

  /// Refuses a key version other than the one this device holds.
  static void _requireHeldKeyVersion(int keyVersion) {
    if (keyVersion != activeKeyVersion && keyVersion != pendingKeyVersion) {
      throw SyncKeyRotatedError(
        seenKeyVersion: keyVersion,
        heldKeyVersion: activeKeyVersion,
      );
    }
  }

  /// Retrieves the 32-byte sync encryption key K_v for the given key version.
  ///
  /// Per Protocol v1 (§8), K_v is generated independently via CSPRNG and is never
  /// derived from the identity seed. For active accounts that were registered
  /// before this migration, we preserve backwards compatibility by migrating the
  /// previous HMAC key into the independent K_v slot once.
  /// Retrieves the sync vault key K_v synchronously from secure storage.
  ///
  /// Throws [StateError] if the key has not been initialized via [init] or
  /// [getSyncKeyAsync] to guarantee no unpersisted key is ever returned.
  List<int> getSyncKey({int? keyVersion}) {
    final version = keyVersion ?? activeKeyVersion;
    _requireHeldKeyVersion(version);
    final storedVaultKey = version == activeKeyVersion
        ? SettingsStore.syncVaultKey
        : SettingsStore.syncPendingKey;
    if (storedVaultKey.isNotEmpty) {
      try {
        final keyBytes = decodeBase64Url(storedVaultKey);
        if (keyBytes.length == 32) {
          return keyBytes;
        }
      } catch (_) {}
    }

    // If an enrolled account lacks stored K_v, fail loudly.
    // A silently-wrong key is worse than a loud failure.
    if (SettingsStore.syncRegisteredOnServer) {
      throw StateError(
        'Sync key K_v is missing on this enrolled device. '
        'Refusing to derive an arbitrary legacy fallback key to prevent silent data corruption. '
        'Please re-pair this device or restore via account recovery.',
      );
    }

    throw StateError(
      'Sync vault key K_v is uninitialized. Call SyncCrypto.init() or getSyncKeyAsync() first.',
    );
  }

  /// Retrieves or generates the sync vault key K_v, ensuring secure persistence is awaited.
  Future<List<int>> getSyncKeyAsync({int? keyVersion}) async {
    final version = keyVersion ?? activeKeyVersion;
    _requireHeldKeyVersion(version);
    if (version != activeKeyVersion) {
      return getSyncKey(keyVersion: version);
    }
    final storedVaultKey = SettingsStore.syncVaultKey;
    if (storedVaultKey.isNotEmpty) {
      try {
        final keyBytes = decodeBase64Url(storedVaultKey);
        if (keyBytes.length == 32) {
          return keyBytes;
        }
      } catch (_) {}
    }

    if (SettingsStore.syncRegisteredOnServer) {
      throw StateError(
        'Sync key K_v is missing on this enrolled device. '
        'Refusing to derive an arbitrary legacy fallback key to prevent silent data corruption. '
        'Please re-pair this device or restore via account recovery.',
      );
    }

    final freshKey = _generateRandomBytes(32);
    final ok = await SettingsStore.setSyncVaultKeySecure(
      base64UrlNoPad(freshKey),
    );
    if (!ok) {
      throw StateError('Failed to persist sync vault key to secure storage');
    }
    return freshKey;
  }

  /// Sets the active 32-byte sync encryption key K_v (e.g. after unwrapping on paired/restored device).
  Future<void> setSyncKey(List<int> syncKey, {int keyVersion = 1}) async {
    if (syncKey.length != 32) {
      throw ArgumentError('Sync key must be exactly 32 bytes');
    }
    // The version travels with the key: a device paired or recovered after a
    // rotation holds the account's current version, not 1.
    final ok = await SettingsStore.setSyncKeyring(
      activeKey: base64UrlNoPad(syncKey),
      activeVersion: keyVersion,
    );
    if (!ok) {
      throw StateError('Failed to persist sync vault key to secure storage');
    }
  }

  /// Encrypts and wraps the 32-byte sync key K_v for a recipient (recovery or device)
  /// using X25519 ECDH + HKDF-SHA256 + XChaCha20-Poly1305 per Protocol v1 (§9).
  ///
  /// Format: `0x01 || epk(32) || nonce(24) || ct(48)` -> 105 bytes.
  Future<List<int>> wrapSyncKey({
    required List<int> syncKey,
    required List<int> recipientX25519Pub,
    required List<int> accountId,
    required int keyVersion,
    String? recipientDeviceId,
    List<int>? customEphemScalar,
    List<int>? customNonce,
  }) async {
    if (syncKey.length != 32) {
      throw ArgumentError('Sync key must be exactly 32 bytes');
    }
    if (recipientX25519Pub.length != 32) {
      throw ArgumentError(
        'Recipient X25519 public key must be exactly 32 bytes',
      );
    }
    if (accountId.length != 32) {
      throw ArgumentError('Account ID must be exactly 32 bytes');
    }

    // 1. Ephemeral X25519 keypair
    final SimpleKeyPair ephemKeyPair;
    if (customEphemScalar != null) {
      ephemKeyPair = await _x25519.newKeyPairFromSeed(customEphemScalar);
    } else {
      ephemKeyPair = await _x25519.newKeyPair();
    }
    final ephemPub = await ephemKeyPair.extractPublicKey();

    // 2. ECDH Shared Secret
    final remotePub = SimplePublicKey(
      recipientX25519Pub,
      type: KeyPairType.x25519,
    );
    final sharedSecret = await _x25519.sharedSecretKey(
      keyPair: ephemKeyPair,
      remotePublicKey: remotePub,
    );
    final sharedBytes = await sharedSecret.extractBytes();
    if (sharedBytes.every((b) => b == 0)) {
      throw ArgumentError('Invalid all-zero X25519 shared secret');
    }

    // 3. Recipient binding (§9)
    final List<int> recipientBinding;
    if (recipientDeviceId != null) {
      recipientBinding = [0x01, ...uuidToBytes(recipientDeviceId)];
    } else {
      recipientBinding = [0x00];
    }

    // 4. HKDF derivation of wrap_key
    // info = "NexxPass/WrapKey/v1" || u32be(key_version) || recipient_binding
    final infoBuilder = BytesBuilder();
    infoBuilder.add(utf8.encode('NexxPass/WrapKey/v1'));
    final kvBytes = ByteData(4)..setUint32(0, keyVersion, Endian.big);
    infoBuilder.add(kvBytes.buffer.asUint8List());
    infoBuilder.add(recipientBinding);

    final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
    final wrapKey = await hkdf.deriveKey(
      secretKey: SecretKey(sharedBytes),
      nonce: accountId,
      info: infoBuilder.toBytes(),
    );

    // 5. AAD = "NexxPass/Wrap/v1" || account_id_32 || u32be(key_version) || recipient_binding
    final aadBuilder = BytesBuilder();
    aadBuilder.add(utf8.encode('NexxPass/Wrap/v1'));
    aadBuilder.add(accountId);
    aadBuilder.add(kvBytes.buffer.asUint8List());
    aadBuilder.add(recipientBinding);

    // 6. Nonce & XChaCha20-Poly1305 encryption
    final nonce = customNonce ?? _generateRandomBytes(24);
    final cipher = Xchacha20.poly1305Aead();
    final secretBox = await cipher.encrypt(
      syncKey,
      secretKey: wrapKey,
      nonce: nonce,
      aad: aadBuilder.toBytes(),
    );

    // 7. Assemble 105-byte wrap: 0x01 || epk(32) || nonce(24) || ct(48)
    final wrap = BytesBuilder();
    wrap.addByte(0x01);
    wrap.add(ephemPub.bytes);
    wrap.add(secretBox.nonce);
    wrap.add(secretBox.cipherText);
    wrap.add(secretBox.mac.bytes);

    return wrap.toBytes();
  }

  /// Unwraps the 32-byte sync key K_v from a 105-byte wrap per Protocol v1 (§9).
  Future<List<int>> unwrapSyncKey({
    required List<int> wrapBytes,
    required SimpleKeyPair recipientKeyPair,
    required List<int> accountId,
    required int keyVersion,
    String? recipientDeviceId,
  }) async {
    if (wrapBytes.length != 105) {
      throw FormatException(
        'Wrap must be exactly 105 bytes: got ${wrapBytes.length}',
      );
    }
    if (wrapBytes[0] != 0x01) {
      throw FormatException('Unsupported wrap version: ${wrapBytes[0]}');
    }

    final epkBytes = wrapBytes.sublist(1, 33);
    final nonce = wrapBytes.sublist(33, 57);
    final cipherText = wrapBytes.sublist(57, 89);
    final macBytes = wrapBytes.sublist(89, 105);

    final ephemPub = SimplePublicKey(epkBytes, type: KeyPairType.x25519);
    final sharedSecret = await _x25519.sharedSecretKey(
      keyPair: recipientKeyPair,
      remotePublicKey: ephemPub,
    );
    final sharedBytes = await sharedSecret.extractBytes();
    if (sharedBytes.every((b) => b == 0)) {
      throw ArgumentError('Invalid all-zero X25519 shared secret');
    }

    final List<int> recipientBinding;
    if (recipientDeviceId != null) {
      recipientBinding = [0x01, ...uuidToBytes(recipientDeviceId)];
    } else {
      recipientBinding = [0x00];
    }

    final infoBuilder = BytesBuilder();
    infoBuilder.add(utf8.encode('NexxPass/WrapKey/v1'));
    final kvBytes = ByteData(4)..setUint32(0, keyVersion, Endian.big);
    infoBuilder.add(kvBytes.buffer.asUint8List());
    infoBuilder.add(recipientBinding);

    final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
    final wrapKey = await hkdf.deriveKey(
      secretKey: SecretKey(sharedBytes),
      nonce: accountId,
      info: infoBuilder.toBytes(),
    );

    final aadBuilder = BytesBuilder();
    aadBuilder.add(utf8.encode('NexxPass/Wrap/v1'));
    aadBuilder.add(accountId);
    aadBuilder.add(kvBytes.buffer.asUint8List());
    aadBuilder.add(recipientBinding);

    final cipher = Xchacha20.poly1305Aead();
    final secretBox = SecretBox(cipherText, nonce: nonce, mac: Mac(macBytes));

    return await cipher.decrypt(
      secretBox,
      secretKey: wrapKey,
      aad: aadBuilder.toBytes(),
    );
  }

  /// Helper to wrap K_v for the recovery identity X25519 public key.
  Future<List<int>> wrapForRecovery({
    required List<int> syncKey,
    required List<int> identityX25519Pub,
    int? keyVersion,
    List<int>? customEphemScalar,
    List<int>? customNonce,
  }) async {
    keyVersion ??= activeKeyVersion;
    return wrapSyncKey(
      syncKey: syncKey,
      recipientX25519Pub: identityX25519Pub,
      accountId: accountId,
      keyVersion: keyVersion,
      recipientDeviceId: null,
      customEphemScalar: customEphemScalar,
      customNonce: customNonce,
    );
  }

  /// Helper to wrap K_v for a specific device's X25519 public key.
  Future<List<int>> wrapForDevice({
    required List<int> syncKey,
    required List<int> deviceX25519Pub,
    required String deviceId,
    int? keyVersion,
    List<int>? customEphemScalar,
    List<int>? customNonce,
  }) async {
    keyVersion ??= activeKeyVersion;
    return wrapSyncKey(
      syncKey: syncKey,
      recipientX25519Pub: deviceX25519Pub,
      accountId: accountId,
      keyVersion: keyVersion,
      recipientDeviceId: deviceId,
      customEphemScalar: customEphemScalar,
      customNonce: customNonce,
    );
  }

  /// Helper to unwrap K_v from a recovery wrap using the local identity X25519 key.
  Future<List<int>> unwrapRecoveryWrap({
    required List<int> wrapBytes,
    int? keyVersion,
  }) async {
    keyVersion ??= activeKeyVersion;
    if (_identityX25519KeyPair == null) await init();
    return unwrapSyncKey(
      wrapBytes: wrapBytes,
      recipientKeyPair: _identityX25519KeyPair!,
      accountId: accountId,
      keyVersion: keyVersion,
      recipientDeviceId: null,
    );
  }

  /// Helper to unwrap K_v from a device wrap using the local device X25519 key.
  Future<List<int>> unwrapDeviceWrap({
    required List<int> wrapBytes,
    int? keyVersion,
    List<int>? accountIdOverride,
  }) async {
    keyVersion ??= activeKeyVersion;
    if (_deviceX25519KeyPair == null) await init(persistToVault: false);
    return unwrapSyncKey(
      wrapBytes: wrapBytes,
      recipientKeyPair: _deviceX25519KeyPair!,
      accountId: accountIdOverride ?? accountId,
      keyVersion: keyVersion,
      recipientDeviceId: deviceId,
    );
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
    int? keyVersion,
  }) async {
    keyVersion ??= writeKeyVersion;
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
    final aadBytes = aad.toBytes();
    late final SecretBox secretBox;
    try {
      secretBox = await algorithm.encrypt(
        plaintext,
        secretKey: secretKey,
        nonce: nonce,
        aad: aadBytes,
      );
    } finally {
      plaintext.fillRange(0, plaintext.length, 0);
      keyBytes.fillRange(0, keyBytes.length, 0);
      aadBytes.fillRange(0, aadBytes.length, 0);
    }

    final envelope = BytesBuilder(copy: false);
    envelope.add(secretBox.nonce);
    envelope.add(secretBox.cipherText);
    envelope.add(secretBox.mac.bytes);

    return base64UrlNoPad(envelope.toBytes());
  }

  /// Encrypt a local record inside Rust so its decrypted JSON never crosses
  /// the FFI boundary during sync.
  Future<String> encryptRecordBlob({
    required String itemId,
    required int newItemVersion,
    int? keyVersion,
  }) async {
    keyVersion ??= writeKeyVersion;
    final override = recordBlobEncryptorOverride;
    if (override != null) {
      return override(
        itemId: itemId,
        newItemVersion: newItemVersion,
        keyVersion: keyVersion,
      );
    }

    final syncKey = getSyncKey(keyVersion: keyVersion);
    try {
      return await rust.syncEncryptRecord(
        itemId: itemId,
        accountId: accountId,
        version: newItemVersion,
        keyVersion: keyVersion,
        syncKey: syncKey,
      );
    } finally {
      syncKey.fillRange(0, syncKey.length, 0);
    }
  }

  /// Decrypts an NPSSv1 encrypted item envelope (§10).
  ///
  /// Verifies AAD and Poly1305 MAC, extracts json_bytes, and decodes UTF-8 JSON.
  Future<String> decryptItemBlob({
    required String envelopeB64u,
    required String itemId,
    required int version,
    int? keyVersion,
  }) async {
    keyVersion ??= activeKeyVersion;
    final envelope = decodeBase64Url(envelopeB64u);
    if (envelope.length < 552) {
      throw FormatException(
        'Decoded envelope too short: ${envelope.length} < 552',
      );
    }
    if (envelope.length > 65536) {
      throw FormatException(
        'Decoded envelope exceeds 64 KiB cap: ${envelope.length} > 65536',
      );
    }

    final nonce = envelope.sublist(0, 24);
    final cipherTextWithTag = envelope.sublist(24);
    final cipherText = cipherTextWithTag.sublist(
      0,
      cipherTextWithTag.length - 16,
    );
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
    final secretBox = SecretBox(cipherText, nonce: nonce, mac: Mac(macBytes));

    final aadBytes = aad.toBytes();
    late final List<int> decrypted;
    try {
      decrypted = await algorithm.decrypt(
        secretBox,
        secretKey: secretKey,
        aad: aadBytes,
      );
    } finally {
      keyBytes.fillRange(0, keyBytes.length, 0);
      aadBytes.fillRange(0, aadBytes.length, 0);
    }

    final plaintext = Uint8List.fromList(decrypted);
    try {
      final bdata = ByteData.sublistView(plaintext);
      final jsonLen = bdata.getUint32(0, Endian.little);
      if (4 + jsonLen > plaintext.length) {
        throw FormatException(
          'Invalid jsonLen: $jsonLen exceeds plaintext length',
        );
      }

      // Verify zero-padding per §10: all padding bytes following the JSON body must be 0x00
      for (var i = 4 + jsonLen; i < plaintext.length; i++) {
        if (plaintext[i] != 0) {
          throw FormatException(
            'Invalid non-zero padding byte at offset $i: ${plaintext[i]}',
          );
        }
      }

      final jsonBytes = Uint8List.fromList(plaintext.sublist(4, 4 + jsonLen));
      try {
        return utf8.decode(jsonBytes);
      } finally {
        jsonBytes.fillRange(0, jsonBytes.length, 0);
      }
    } finally {
      plaintext.fillRange(0, plaintext.length, 0);
      if (decrypted is Uint8List) {
        decrypted.fillRange(0, decrypted.length, 0);
      }
    }
  }
}
