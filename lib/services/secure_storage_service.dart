import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Hardware Keystore-backed storage used only to migrate legacy sync keys.
/// New sync secrets are encrypted under the vault DEK by the Rust core.
///
/// On Android, this delegates through the `com.nexxserve.nexxpass/secure_storage`
/// platform channel to `EncryptedSharedPreferences`, which stores entries
/// encrypted with AES-256-GCM under an Android Keystore / StrongBox master key.
///
/// In unit tests or desktop environments where the platform channel is absent,
/// it falls back gracefully to an in-memory storage dictionary.
class SecureStorageService {
  static final SecureStorageService instance = SecureStorageService._();
  SecureStorageService._();

  static const MethodChannel _channel = MethodChannel(
    'com.nexxserve.nexxpass/secure_storage',
  );

  /// Test hooks for injecting hardware Keystore write failures.
  @visibleForTesting
  static bool simulateWriteFailure = false;

  @visibleForTesting
  static Set<String> simulateWriteFailureKeys = {};

  final Map<String, String> _inMemoryFallback = {};

  bool get _isAndroid => !kIsWeb && Platform.isAndroid;

  /// Write a legacy secret key-value pair into hardware-backed encrypted storage.
  /// Fail-closed: returns false if the hardware-backed write cannot be verified.
  Future<bool> write(String key, String value) async {
    if (simulateWriteFailure || simulateWriteFailureKeys.contains(key)) {
      debugPrint(
        '[SecureStorageService] Simulating hardware write failure for key: $key',
      );
      return false;
    }
    if (!_isAndroid) {
      _inMemoryFallback[key] = value;
      return true;
    }
    try {
      final res = await _channel.invokeMethod<bool>('writeSecure', {
        'key': key,
        'value': value,
      });
      if (res == true) {
        _inMemoryFallback[key] = value;
        return true;
      }
      return false;
    } catch (e) {
      debugPrint('[SecureStorageService] writeSecure failed: $e');
      return false;
    }
  }

  /// Read a secret string from hardware-backed encrypted storage.
  /// Fail-closed: does not fall back to in-memory cache if hardware read fails or returns null.
  Future<String?> read(String key) async {
    if (!_isAndroid) {
      return _inMemoryFallback[key];
    }
    try {
      final res = await _channel.invokeMethod<String?>('readSecure', {
        'key': key,
      });
      if (res != null) {
        _inMemoryFallback[key] = res;
        return res;
      }
      _inMemoryFallback.remove(key);
      return null;
    } catch (e) {
      debugPrint('[SecureStorageService] readSecure failed: $e');
      return null;
    }
  }

  /// Delete a key from hardware-backed encrypted storage.
  /// Fail-closed: returns false if hardware deletion fails.
  Future<bool> delete(String key) async {
    if (!_isAndroid) {
      _inMemoryFallback.remove(key);
      return true;
    }
    try {
      final res = await _channel.invokeMethod<bool>('deleteSecure', {
        'key': key,
      });
      if (res == true) {
        _inMemoryFallback.remove(key);
        return true;
      }
      return false;
    } catch (e) {
      debugPrint('[SecureStorageService] deleteSecure failed: $e');
      return false;
    }
  }

  /// Purge all sensitive cached keys from the in-memory fallback map upon vault lock.
  void clearMemoryCaches() {
    _inMemoryFallback.clear();
  }

  /// Clear all entries from hardware-backed encrypted storage.
  /// Fail-closed: returns false if hardware clear fails.
  Future<bool> clear() async {
    if (!_isAndroid) {
      _inMemoryFallback.clear();
      return true;
    }
    try {
      final res = await _channel.invokeMethod<bool>('clearSecure');
      if (res == true) {
        _inMemoryFallback.clear();
        return true;
      }
      return false;
    } catch (e) {
      debugPrint('[SecureStorageService] clearSecure failed: $e');
      return false;
    }
  }
}
