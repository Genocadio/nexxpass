import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' hide Hmac;
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';

import '../../core/constants/settings_store.dart';
import '../../services/vault_service.dart';
import 'sync_client.dart';
import 'sync_crypto.dart';
import 'sync_engine.dart';

/// Thrown when an account recovery file is malformed, unrecognized, or truncated.
class RecoveryInvalidFormatException implements Exception {
  final String message;
  const RecoveryInvalidFormatException(this.message);

  @override
  String toString() => 'RecoveryInvalidFormatException: $message';
}

/// Thrown when decrypting account recovery data fails due to an incorrect master password
/// or authentication tag failure.
class RecoveryInvalidPasswordException implements Exception {
  final String message;
  const RecoveryInvalidPasswordException(
      [this.message = 'Incorrect master password or corrupted recovery backup']);

  @override
  String toString() => 'RecoveryInvalidPasswordException: $message';
}

/// Thrown when the inner data hash verification fails, indicating that the account recovery
/// payload was modified, damaged, or tampered with.
class RecoveryTamperedException implements Exception {
  final String message;
  const RecoveryTamperedException(
      [this.message = 'Account recovery payload has been tampered with or corrupted']);

  @override
  String toString() => 'RecoveryTamperedException: $message';
}

/// Portable representation of account credentials required to restore sync without typing.
class AccountRecoveryData {
  final String accountId;
  final String identityPrivateKey;
  final String serverUrl;
  final String vaultKey;
  final int createdAt;
  final int version;

  const AccountRecoveryData({
    required this.accountId,
    required this.identityPrivateKey,
    required this.serverUrl,
    this.vaultKey = '',
    required this.createdAt,
    this.version = 1,
  });

  Map<String, dynamic> toJson() => {
        'version': version,
        'account_id': accountId,
        'identity_private_key': identityPrivateKey,
        'server_url': serverUrl,
        'vault_key': vaultKey,
        'created_at': createdAt,
      };

  factory AccountRecoveryData.fromJson(Map<String, dynamic> json) {
    return AccountRecoveryData(
      accountId: json['account_id'] as String? ?? '',
      identityPrivateKey: json['identity_private_key'] as String? ?? '',
      serverUrl: json['server_url'] as String? ?? '',
      vaultKey: json['vault_key'] as String? ?? '',
      createdAt: json['created_at'] as int? ?? 0,
      version: json['version'] as int? ?? 1,
    );
  }
}

/// Service managing export and import of encrypted account recovery backups.
///
/// Ensures zero-knowledge recovery can be backed up to an encrypted file protected
/// strictly by the user's Master Password (biometrics strictly disallowed for recovery export/import).
///
/// Features a tamper-evident envelope:
/// 1. Takes hash of the account recovery data.
/// 2. Packages [length || data_hash || data_bytes].
/// 3. Encrypts using AES-256-GCM with PBKDF2(master_password, salt).
/// 4. On import: reverses the process, authenticates the ciphertext, and validates
///    the inner payload hash to guarantee data integrity and authenticity.
class AccountRecoveryService {
  static final AccountRecoveryService instance = AccountRecoveryService._();
  AccountRecoveryService._();

  static const List<int> magicBytes = [0x4E, 0x58, 0x50, 0x52, 0x45, 0x43, 0x30, 0x31]; // 'NXPREC01'
  static const int currentFormatVersion = 1;
  static const int saltLength = 16;
  static const int nonceLength = 12; // 96-bit standard AES-GCM nonce
  static const int macLength = 16; // 128-bit authentication tag
  static int pbkdf2Iterations = 100000;

  static final AesGcm _aesGcm = AesGcm.with256bits();
  static final Uint8List _aad = Uint8List.fromList(utf8.encode('NexxPass/AccountRecovery/v1'));

  static Pbkdf2 get _pbkdf2 => Pbkdf2(
        macAlgorithm: Hmac.sha256(),
        iterations: pbkdf2Iterations,
        bits: 256,
      );

  static List<int> _generateRandomBytes(int length) {
    final rnd = Random.secure();
    return List<int>.generate(length, (_) => rnd.nextInt(256));
  }

  /// Exports the current account recovery credentials encrypted with [masterPassword].
  ///
  /// Strictly requires master password verification. Biometrics must not be used.
  Future<Uint8List> exportEncryptedRecovery({
    required String masterPassword,
    AccountRecoveryData? customData,
  }) async {
    if (masterPassword.isEmpty) {
      throw const RecoveryInvalidPasswordException('Master password cannot be empty');
    }

    // 1. Gather account recovery credentials
    final idKey = SettingsStore.syncIdentityPrivateKey.isNotEmpty
        ? SettingsStore.syncIdentityPrivateKey
        : SyncCrypto.instance.identityPrivateKeyBase64Url;

    final accId = SettingsStore.syncAccountId.isNotEmpty
        ? SettingsStore.syncAccountId
        : SyncCrypto.instance.accountIdBase64Url;

    final vaultKey = SettingsStore.syncVaultKey.isNotEmpty
        ? SettingsStore.syncVaultKey
        : SyncCrypto.base64UrlNoPad(SyncCrypto.instance.getSyncKey());

    final data = customData ??
        AccountRecoveryData(
          accountId: accId,
          identityPrivateKey: idKey,
          serverUrl: SettingsStore.syncServerUrl,
          vaultKey: vaultKey,
          createdAt: DateTime.now().millisecondsSinceEpoch,
        );

    if (data.accountId.isEmpty || data.identityPrivateKey.isEmpty) {
      throw StateError('Cannot export account recovery: no active sync account found.');
    }

    // 2. Serialize data and take hash for tampering detection
    final dataJson = jsonEncode(data.toJson());
    final dataBytes = Uint8List.fromList(utf8.encode(dataJson));
    final dataHash = Uint8List.fromList(sha256.convert(dataBytes).bytes); // 32 bytes

    // 3. Package inner envelope: [4 bytes data_len (big-endian) || 32 bytes hash || data_bytes]
    final innerBuffer = ByteData(4 + dataHash.length + dataBytes.length);
    innerBuffer.setUint32(0, dataBytes.length, Endian.big);
    final innerBytes = innerBuffer.buffer.asUint8List();
    innerBytes.setRange(4, 4 + 32, dataHash);
    innerBytes.setRange(4 + 32, 4 + 32 + dataBytes.length, dataBytes);

    // 4. Derive key from master password + random salt
    final salt = _generateRandomBytes(saltLength);
    final passwordBytes = encodeMasterPassword(masterPassword);
    final secretKey = SecretKey(passwordBytes);
    final derivedSecretKey = await _pbkdf2.deriveKey(
      secretKey: secretKey,
      nonce: salt,
    );

    // 5. Encrypt with AES-256-GCM + AAD
    final nonce = _generateRandomBytes(nonceLength);
    final secretBox = await _aesGcm.encrypt(
      innerBytes,
      secretKey: derivedSecretKey,
      nonce: nonce,
      aad: _aad,
    );

    // 6. Assemble complete file:
    // [8B MAGIC] || [1B VERSION] || [16B SALT] || [12B NONCE] || [CIPHERTEXT + 16B MAC]
    final totalLen = magicBytes.length + 1 + saltLength + nonceLength + secretBox.cipherText.length + secretBox.mac.bytes.length;
    final fileBytes = Uint8List(totalLen);
    var offset = 0;

    fileBytes.setRange(offset, offset + magicBytes.length, magicBytes);
    offset += magicBytes.length;

    fileBytes[offset] = currentFormatVersion;
    offset += 1;

    fileBytes.setRange(offset, offset + saltLength, salt);
    offset += saltLength;

    fileBytes.setRange(offset, offset + nonceLength, nonce);
    offset += nonceLength;

    fileBytes.setRange(offset, offset + secretBox.cipherText.length, secretBox.cipherText);
    offset += secretBox.cipherText.length;

    fileBytes.setRange(offset, offset + secretBox.mac.bytes.length, secretBox.mac.bytes);

    return fileBytes;
  }

  /// Decrypts and authenticates an encrypted account recovery backup file.
  ///
  /// Reverses the export process:
  /// 1. Validates magic header and file envelope.
  /// 2. Derives AES key from master password and stored salt.
  /// 3. Authenticates and decrypts the ciphertext.
  /// 4. Recomputes the data hash and checks for tampering.
  /// 5. Deserializes and returns [AccountRecoveryData].
  Future<AccountRecoveryData> importEncryptedRecovery({
    required Uint8List fileBytes,
    required String masterPassword,
  }) async {
    final minLen = magicBytes.length + 1 + saltLength + nonceLength + macLength;
    if (fileBytes.length < minLen) {
      throw const RecoveryInvalidFormatException('File is too short to be a valid recovery backup');
    }

    // 1. Verify magic header
    for (var i = 0; i < magicBytes.length; i++) {
      if (fileBytes[i] != magicBytes[i]) {
        throw const RecoveryInvalidFormatException('Invalid magic header: not a NexxPass recovery backup');
      }
    }

    var offset = magicBytes.length;
    final formatVersion = fileBytes[offset];
    offset += 1;

    if (formatVersion != currentFormatVersion) {
      throw RecoveryInvalidFormatException('Unsupported recovery format version: $formatVersion');
    }

    // 2. Extract salt, nonce, and ciphertext + mac
    final salt = fileBytes.sublist(offset, offset + saltLength);
    offset += saltLength;

    final nonce = fileBytes.sublist(offset, offset + nonceLength);
    offset += nonceLength;

    final encryptedPayload = fileBytes.sublist(offset);
    if (encryptedPayload.length < macLength) {
      throw const RecoveryInvalidFormatException('Encrypted payload is missing authentication tag');
    }

    final cipherTextLen = encryptedPayload.length - macLength;
    final cipherText = encryptedPayload.sublist(0, cipherTextLen);
    final macBytes = encryptedPayload.sublist(cipherTextLen);

    // 3. Derive key using master password
    final passwordBytes = encodeMasterPassword(masterPassword);
    final secretKey = SecretKey(passwordBytes);
    final derivedSecretKey = await _pbkdf2.deriveKey(
      secretKey: secretKey,
      nonce: salt,
    );

    // 4. Authenticate and decrypt
    final secretBox = SecretBox(
      cipherText,
      nonce: nonce,
      mac: Mac(macBytes),
    );

    final Uint8List innerBytes;
    try {
      final decrypted = await _aesGcm.decrypt(
        secretBox,
        secretKey: derivedSecretKey,
        aad: _aad,
      );
      innerBytes = Uint8List.fromList(decrypted);
    } catch (_) {
      throw const RecoveryInvalidPasswordException(
          'Incorrect master password or corrupted recovery backup');
    }

    // 5. Unpack inner envelope: [4B len || 32B data_hash || data_bytes]
    if (innerBytes.length < 36) {
      throw const RecoveryTamperedException('Decrypted payload structure is truncated');
    }

    final byteData = ByteData.sublistView(innerBytes);
    final declaredLen = byteData.getUint32(0, Endian.big);
    final storedHash = innerBytes.sublist(4, 36);
    final dataBytes = innerBytes.sublist(36);

    if (dataBytes.length != declaredLen) {
      throw const RecoveryTamperedException('Decrypted data length mismatch: payload may be tampered');
    }

    // 6. Verify data hash (detect tampering)
    final computedHash = sha256.convert(dataBytes).bytes;
    var hashMatch = true;
    for (var i = 0; i < 32; i++) {
      if (storedHash[i] != computedHash[i]) {
        hashMatch = false;
        break;
      }
    }

    if (!hashMatch) {
      throw const RecoveryTamperedException(
          'Account recovery payload hash does not match: file has been tampered with');
    }

    // 7. Deserialize JSON
    try {
      final jsonStr = utf8.decode(dataBytes);
      final json = jsonDecode(jsonStr) as Map<String, dynamic>;
      final recoveryData = AccountRecoveryData.fromJson(json);

      if (recoveryData.accountId.isEmpty || recoveryData.identityPrivateKey.isEmpty) {
        throw const RecoveryTamperedException('Recovery data is missing required account credentials');
      }

      return recoveryData;
    } catch (e) {
      if (e is RecoveryTamperedException) rethrow;
      throw RecoveryTamperedException('Failed to parse recovery credentials: $e');
    }
  }

  /// Applies verified recovery credentials to the local device and re-initializes sync.
  Future<void> applyRecoveryData(AccountRecoveryData data, {SyncClient? syncClient}) async {
    if (data.accountId.isEmpty || data.identityPrivateKey.isEmpty) {
      throw ArgumentError('Account ID and Identity Key are required.');
    }

    SettingsStore.syncAccountId = data.accountId;
    SettingsStore.syncIdentityPrivateKey = data.identityPrivateKey;
    if (data.vaultKey.isNotEmpty) {
      SettingsStore.syncVaultKey = data.vaultKey;
    }
    if (data.serverUrl.isNotEmpty) {
      SettingsStore.syncServerUrl = data.serverUrl;
    }
    SettingsStore.syncEnabled = true;
    SettingsStore.syncRegisteredOnServer = false;
    SettingsStore.syncInitialSeeded = true;
    SettingsStore.syncWatermarkSeq = 0;

    // Always generate a fresh device session so this device has its own unique session
    await SyncCrypto.instance.generateNewDeviceSession();
    await SyncCrypto.instance.init();

    // Enroll this device on the server using the restored identity key
    final client = syncClient ?? SyncClient();
    try {
      // If vault key was not restored locally, retrieve and unwrap recovery wrap (§9)
      if (SettingsStore.syncVaultKey.isEmpty) {
        try {
          final recoveryWraps = await client.getRecoveryWraps();
          for (final w in recoveryWraps) {
            final keyVer = (w['key_version'] as num?)?.toInt() ?? 1;
            final wrapStr = w['wrap'] as String? ?? '';
            if (wrapStr.isNotEmpty) {
              final wrapBytes = SyncCrypto.decodeBase64Url(wrapStr);
              final unwrappedKv = await SyncCrypto.instance.unwrapRecoveryWrap(
                wrapBytes: wrapBytes,
                keyVersion: keyVer,
              );
              SyncCrypto.instance.setSyncKey(unwrappedKv);
              debugPrint('[Recovery] Successfully unwrapped Kv from recovery wrap for key_version $keyVer');
              break;
            }
          }
        } catch (e) {
          debugPrint('[Recovery] Note on recovery wrap unwrap: $e');
        }
      }

      final devEdPub = await SyncCrypto.instance.devicePublicKeyBase64Url;
      final devXPub =
          await SyncCrypto.instance.deviceX25519PublicKeyBase64Url;
      final label = Platform.isAndroid
          ? 'Android Phone'
          : Platform.isIOS
              ? 'iPhone'
              : 'NexxPass Device';
      await client.registerDevice(
        deviceId: SyncCrypto.instance.deviceId,
        deviceEd25519Pub: devEdPub,
        deviceX25519Pub: devXPub,
        deviceLabel: label,
      );
      SettingsStore.syncRegisteredOnServer = true;
      debugPrint('[Recovery] Device enrolled successfully on sync server.');
    } catch (e) {
      debugPrint('[Recovery] Device enrollment note: $e');
    } finally {
      if (syncClient == null) {
        client.close();
      }
    }

    unawaited(SyncEngine.instance.triggerSync(silent: false));
  }
}
