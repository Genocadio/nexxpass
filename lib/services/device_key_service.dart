import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/rust_api.dart' as rust;

/// The device Secret Key: a random 32-byte key mixed into the master
/// password's key (`docs/vault-format.md` §10), so a copied vault file alone
/// cannot be opened by guessing the password.
///
/// The platform keeps it: the login keychain (or the data-protection
/// Keychain in team-signed builds) on macOS, Keystore-sealed prefs on
/// Android. It never goes into the vault file, a backup or sync. This class
/// moves it between the platform and Rust; Rust does the cryptography.
///
/// Losing the stored key means the master password alone no longer opens
/// this device's vault: Touch ID / biometric unlock still does if enrolled,
/// and sync or the recovery export brings the data back otherwise.
class DeviceKeyService {
  DeviceKeyService._();
  static final DeviceKeyService instance = DeviceKeyService._();

  static const MethodChannel _channel = MethodChannel(
    'com.nexxserve.nexxpass/device_key',
  );

  /// Platforms with a store for the key.
  bool get isSupported => !kIsWeb && (Platform.isAndroid || Platform.isMacOS);

  /// Whether the vault's master password needs the device key. Needs the
  /// vault path registered with Rust.
  Future<bool> isRequired() async {
    try {
      return await rust.deviceKeyRequired();
    } catch (_) {
      return false;
    }
  }

  /// Hands the stored key to Rust when the vault needs it. Without a stored
  /// key this does nothing, and the master-password check then fails with
  /// `DeviceKeyMissingError`.
  Future<void> provideIfRequired() async {
    if (!isSupported || !await isRequired()) return;
    final key = await _read();
    if (key == null) return;
    try {
      await rust.provideDeviceKey(key: key);
    } finally {
      key.fillRange(0, key.length, 0);
    }
  }

  /// Turns the key on. Stores a fresh key, reads it back, and only then mixes
  /// it into the vault, so the vault never needs a key that was not stored.
  /// Needs the vault unlocked and the master password.
  Future<void> enable(Uint8List masterPassword) async {
    if (!isSupported) {
      throw UnsupportedError('No device key store on this platform');
    }
    final key = Uint8List.fromList(await rust.generateDeviceKey());
    try {
      if (!await _write(key)) {
        throw const DeviceKeyStoreException('The key could not be stored');
      }
      final back = await _read();
      final same = back != null && listEquals(back, key);
      back?.fillRange(0, back.length, 0);
      if (!same) {
        await _delete();
        throw const DeviceKeyStoreException('The stored key did not read back');
      }
      try {
        await rust.enableDeviceKey(masterPassword: masterPassword, key: key);
      } catch (_) {
        await _delete();
        rethrow;
      }
    } finally {
      key.fillRange(0, key.length, 0);
    }
  }

  /// Turns the key off: the master password alone opens the vault again.
  /// The stored key is deleted only after the vault stopped needing it.
  Future<void> disable(Uint8List masterPassword) async {
    await provideIfRequired();
    await rust.disableDeviceKey(masterPassword: masterPassword);
    await _delete();
  }

  /// Whether a key is stored on this device.
  Future<bool> isStored() async {
    final key = await _read();
    key?.fillRange(0, key.length, 0);
    return key != null;
  }

  Future<Uint8List?> _read() async {
    try {
      final key = await _channel.invokeMethod<Uint8List>('read');
      return key == null || key.length != 32 ? null : key;
    } catch (e) {
      debugPrint('[DeviceKey] read failed: $e');
      return null;
    }
  }

  Future<bool> _write(Uint8List key) async {
    try {
      return await _channel.invokeMethod<bool>('write', {'key': key}) ?? false;
    } catch (e) {
      debugPrint('[DeviceKey] write failed: $e');
      return false;
    }
  }

  Future<bool> _delete() async {
    try {
      return await _channel.invokeMethod<bool>('delete') ?? false;
    } catch (e) {
      debugPrint('[DeviceKey] delete failed: $e');
      return false;
    }
  }
}

/// The platform refused to store or return the device key.
class DeviceKeyStoreException implements Exception {
  const DeviceKeyStoreException(this.message);
  final String message;
  @override
  String toString() => message;
}
