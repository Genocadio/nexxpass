import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../services/secure_storage_service.dart';
import '../../services/sync/sync_engine.dart';
import '../rust/api/core.dart' as rust;
import '../rust/frb_generated.dart';

/// Pre-loaded, synchronous settings store.
///
/// Initialized via [init] in [main] before [runApp].
/// Falls back to in-memory defaults in tests where [init] is not called.
/// All reads are synchronous; all writes persist to SharedPreferences.
class SettingsStore {
  static SharedPreferences? _prefs;

  static int get clipboardTimeout => _prefs?.getInt('clipboard_timeout') ?? 30;
  static int get autoLockTimeout => _prefs?.getInt('auto_lock_timeout') ?? 120;
  static bool get flagSecure => _prefs?.getBool('flag_secure') ?? true;
  // Opt-in: favicons are fetched from Google's public s2 endpoint, so
  // defaulting on would make a vault that promises "no tracking" phone home
  // the moment a record list renders.
  static bool get websiteIcons => _prefs?.getBool('website_icons') ?? false;
  static String get themeMode => _prefs?.getString('theme_mode') ?? 'system';

  // Cloud Backup & Sync: Default false (100% local by default).
  static bool? _inMemorySyncEnabled;
  static String? _inMemorySyncServerUrl;
  static String? _inMemorySyncAccountId;
  static String? _inMemorySyncDeviceId;
  static String? _inMemorySyncDevicePrivateKey;
  static String? _inMemorySyncIdentityPrivateKey;
  static String? _inMemorySyncVaultKey;
  static bool? _inMemorySyncRegisteredOnServer;
  static int? _inMemorySyncLastSyncedAt;
  static int? _inMemorySyncWatermarkSeq;
  static bool? _inMemorySyncInitialSeeded;

  static const String defaultSyncServerUrl = 'https://pass.nexxserve.dev';

  /// Validates whether a sync server URL uses secure TLS (HTTPS).
  /// Plain HTTP is strictly forbidden in production, and only permitted
  /// for local loopback addresses (localhost/127.0.0.1/10.0.2.2) in debug mode.
  static bool isAllowedSyncUrl(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return false;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || !uri.hasAuthority) return false;
    if (uri.scheme == 'https') return true;
    if (kDebugMode &&
        uri.scheme == 'http' &&
        (uri.host == 'localhost' ||
            uri.host == '127.0.0.1' ||
            uri.host == '10.0.2.2')) {
      return true;
    }
    return false;
  }

  static bool get syncEnabled =>
      _prefs?.getBool('sync_enabled') ?? _inMemorySyncEnabled ?? false;
  static String get syncServerUrl {
    final configured =
        _prefs?.getString('sync_server_url') ?? _inMemorySyncServerUrl;
    if (configured == null || configured.trim().isEmpty) {
      return defaultSyncServerUrl;
    }
    final trimmed = configured.trim();
    if (!isAllowedSyncUrl(trimmed)) {
      return defaultSyncServerUrl;
    }
    return trimmed;
  }
  static String get syncAccountId =>
      _prefs?.getString('sync_account_id') ?? _inMemorySyncAccountId ?? '';
  static String get syncDeviceId =>
      _prefs?.getString('sync_device_id') ?? _inMemorySyncDeviceId ?? '';
  static String get syncDevicePrivateKey =>
      _inMemorySyncDevicePrivateKey ?? '';
  static String get syncIdentityPrivateKey =>
      _inMemorySyncIdentityPrivateKey ?? '';
  static String get syncVaultKey =>
      _inMemorySyncVaultKey ?? '';
  static bool get syncRegisteredOnServer =>
      _prefs?.getBool('sync_registered_on_server') ??
      _inMemorySyncRegisteredOnServer ??
      false;
  static int? get syncLastSyncedAt =>
      _prefs?.getInt('sync_last_synced_at') ?? _inMemorySyncLastSyncedAt;
  static int get syncWatermarkSeq =>
      _prefs?.getInt('sync_watermark_seq') ?? _inMemorySyncWatermarkSeq ?? 0;
  static bool get syncInitialSeeded =>
      _prefs?.getBool('sync_initial_seeded') ??
      _inMemorySyncInitialSeeded ??
      false;

  static set clipboardTimeout(int v) => _prefs?.setInt('clipboard_timeout', v);
  static set autoLockTimeout(int v) => _prefs?.setInt('auto_lock_timeout', v);
  static set flagSecure(bool v) => _prefs?.setBool('flag_secure', v);
  static set websiteIcons(bool v) => _prefs?.setBool('website_icons', v);
  static set themeMode(String v) => _prefs?.setString('theme_mode', v);

  static set syncEnabled(bool v) {
    _inMemorySyncEnabled = v;
    _prefs?.setBool('sync_enabled', v);
  }

  static set syncServerUrl(String v) {
    final trimmed = v.trim();
    if (isAllowedSyncUrl(trimmed)) {
      _inMemorySyncServerUrl = trimmed;
      _prefs?.setString('sync_server_url', trimmed);
    } else {
      _inMemorySyncServerUrl = defaultSyncServerUrl;
      _prefs?.setString('sync_server_url', defaultSyncServerUrl);
    }
  }

  static set syncAccountId(String v) {
    _inMemorySyncAccountId = v;
    _prefs?.setString('sync_account_id', v);
  }

  static set syncDeviceId(String v) {
    _inMemorySyncDeviceId = v;
    _prefs?.setString('sync_device_id', v);
  }

  static Future<bool> setSyncDevicePrivateKeySecure(String v) async {
    _inMemorySyncDevicePrivateKey = v;
    final ok = await SecureStorageService.instance.write('sync_device_private_key', v);
    if (ok) {
      await _prefs?.remove('sync_device_private_key');
      return true;
    } else {
      debugPrint('[SettingsStore] Failed to write sync_device_private_key to Keystore! Aborting without saving to plaintext prefs.');
      _inMemorySyncDevicePrivateKey = null;
      await _prefs?.remove('sync_device_private_key');
      SyncEngine.instance.stateNotifier.value = SyncState.error;
      return false;
    }
  }

  static Future<bool> setSyncIdentityPrivateKeySecure(String v) async {
    _inMemorySyncIdentityPrivateKey = v;
    final ok = await SecureStorageService.instance.write('sync_identity_private_key', v);
    if (ok) {
      await _prefs?.remove('sync_identity_private_key');
      return true;
    } else {
      debugPrint('[SettingsStore] Failed to write sync_identity_private_key to Keystore! Aborting without saving to plaintext prefs.');
      _inMemorySyncIdentityPrivateKey = null;
      await _prefs?.remove('sync_identity_private_key');
      SyncEngine.instance.stateNotifier.value = SyncState.error;
      return false;
    }
  }

  static Future<bool> setSyncVaultKeySecure(String v) async {
    _inMemorySyncVaultKey = v;
    final ok = await SecureStorageService.instance.write('sync_vault_key', v);
    if (ok) {
      await _prefs?.remove('sync_vault_key');
      return true;
    } else {
      debugPrint('[SettingsStore] Failed to write sync_vault_key to Keystore! Aborting without saving to plaintext prefs.');
      _inMemorySyncVaultKey = null;
      await _prefs?.remove('sync_vault_key');
      SyncEngine.instance.stateNotifier.value = SyncState.error;
      return false;
    }
  }

  static set syncDevicePrivateKey(String v) {
    unawaited(setSyncDevicePrivateKeySecure(v));
  }

  static set syncIdentityPrivateKey(String v) {
    unawaited(setSyncIdentityPrivateKeySecure(v));
  }

  static set syncVaultKey(String v) {
    unawaited(setSyncVaultKeySecure(v));
  }

  static set syncRegisteredOnServer(bool v) {
    _inMemorySyncRegisteredOnServer = v;
    _prefs?.setBool('sync_registered_on_server', v);
  }

  static set syncWatermarkSeq(int v) {
    _inMemorySyncWatermarkSeq = v;
    _prefs?.setInt('sync_watermark_seq', v);
    if (RustLib.instance.initialized) {
      unawaited(rust.syncMetaSetWatermark(watermarkSeq: v).catchError((_) {}));
    }
  }

  static set syncInitialSeeded(bool v) {
    _inMemorySyncInitialSeeded = v;
    _prefs?.setBool('sync_initial_seeded', v);
  }

  static set syncLastSyncedAt(int? v) {
    _inMemorySyncLastSyncedAt = v;
    if (v == null) {
      _prefs?.remove('sync_last_synced_at');
    } else {
      _prefs?.setInt('sync_last_synced_at', v);
      if (RustLib.instance.initialized) {
        unawaited(rust.syncMetaSetLastSynced(timestamp: v).catchError((_) {}));
      }
    }
  }

  /// Load from disk and Android Keystore secure storage. Call once in [main] before [runApp].
  static Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();

    // Check if watermark is stored in SQLite
    if (RustLib.instance.initialized) {
      try {
        final dbWatermark = (await rust.syncMetaGetWatermark()).toInt();
        if (dbWatermark > 0) {
          _inMemorySyncWatermarkSeq = dbWatermark;
        }
      } catch (_) {}
    }

    // Load Keystore-backed cryptographic seeds
    await loadSecureKeys();
  }

  /// Clears sensitive plaintext key material from Dart memory when the vault locks
  /// or when switching accounts.
  static void clearSensitiveCaches() {
    _inMemorySyncDevicePrivateKey = null;
    _inMemorySyncIdentityPrivateKey = null;
    _inMemorySyncVaultKey = null;
  }

  /// Reloads cryptographic secrets from hardware Keystore into memory upon vault unlock.
  static Future<void> loadSecureKeys() async {
    final secureDevKey = await SecureStorageService.instance.read('sync_device_private_key');
    final secureIdKey = await SecureStorageService.instance.read('sync_identity_private_key');
    final secureVaultKey = await SecureStorageService.instance.read('sync_vault_key');

    // Migration from legacy plaintext prefs to Keystore if needed
    final legacyDevKey = _prefs?.getString('sync_device_private_key');
    if (secureDevKey != null && secureDevKey.isNotEmpty) {
      _inMemorySyncDevicePrivateKey = secureDevKey;
      _prefs?.remove('sync_device_private_key');
    } else if (legacyDevKey != null && legacyDevKey.isNotEmpty) {
      final ok = await SecureStorageService.instance.write('sync_device_private_key', legacyDevKey);
      _prefs?.remove('sync_device_private_key');
      if (ok) {
        _inMemorySyncDevicePrivateKey = legacyDevKey;
      } else {
        debugPrint('[SettingsStore] Failed to migrate sync_device_private_key to Keystore! Purging plaintext copy.');
        _inMemorySyncDevicePrivateKey = null;
        SyncEngine.instance.stateNotifier.value = SyncState.error;
      }
    }

    final legacyIdKey = _prefs?.getString('sync_identity_private_key');
    if (secureIdKey != null && secureIdKey.isNotEmpty) {
      _inMemorySyncIdentityPrivateKey = secureIdKey;
      _prefs?.remove('sync_identity_private_key');
    } else if (legacyIdKey != null && legacyIdKey.isNotEmpty) {
      final ok = await SecureStorageService.instance.write('sync_identity_private_key', legacyIdKey);
      _prefs?.remove('sync_identity_private_key');
      if (ok) {
        _inMemorySyncIdentityPrivateKey = legacyIdKey;
      } else {
        debugPrint('[SettingsStore] Failed to migrate sync_identity_private_key to Keystore! Purging plaintext copy.');
        _inMemorySyncIdentityPrivateKey = null;
        SyncEngine.instance.stateNotifier.value = SyncState.error;
      }
    }

    final legacyVaultKey = _prefs?.getString('sync_vault_key');
    if (secureVaultKey != null && secureVaultKey.isNotEmpty) {
      _inMemorySyncVaultKey = secureVaultKey;
      _prefs?.remove('sync_vault_key');
    } else if (legacyVaultKey != null && legacyVaultKey.isNotEmpty) {
      final ok = await SecureStorageService.instance.write('sync_vault_key', legacyVaultKey);
      _prefs?.remove('sync_vault_key');
      if (ok) {
        _inMemorySyncVaultKey = legacyVaultKey;
      } else {
        debugPrint('[SettingsStore] Failed to migrate sync_vault_key to Keystore! Purging plaintext copy.');
        _inMemorySyncVaultKey = null;
        SyncEngine.instance.stateNotifier.value = SyncState.error;
      }
    }
  }

  /// Reset in-memory cached state for unit testing.
  static void resetSyncKeysForTesting() {
    _inMemorySyncDevicePrivateKey = null;
    _inMemorySyncIdentityPrivateKey = null;
    _inMemorySyncVaultKey = null;
    _inMemorySyncAccountId = null;
    _inMemorySyncDeviceId = null;
    _inMemorySyncEnabled = null;
    _inMemorySyncRegisteredOnServer = null;
    _inMemorySyncWatermarkSeq = null;
    _inMemorySyncInitialSeeded = null;
    _inMemorySyncLastSyncedAt = null;
  }
}
