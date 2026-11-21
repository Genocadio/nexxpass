import 'dart:async';
import 'dart:convert';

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

  @visibleForTesting
  static Future<List<int>?> Function()? syncSecretsReadOverride;
  @visibleForTesting
  static Future<void> Function(List<int>)? syncSecretsWriteOverride;

  static int get clipboardTimeout => _prefs?.getInt('clipboard_timeout') ?? 30;
  static int get autoLockTimeout => _prefs?.getInt('auto_lock_timeout') ?? 120;
  static bool get flagSecure => _prefs?.getBool('flag_secure') ?? true;
  static bool get lockOnScreenLock =>
      _prefs?.getBool('lock_on_screen_lock') ?? true;
  static bool get lockOnWindowClose =>
      _prefs?.getBool('lock_on_window_close') ?? false;
  static bool get localOnlyClipboard =>
      _prefs?.getBool('local_only_clipboard') ?? true;
  // Opt-in: favicons are fetched from Google's public s2 endpoint, so
  // defaulting on would make a vault that promises "no tracking" phone home
  // the moment a record list renders.
  static bool get websiteIcons => _prefs?.getBool('website_icons') ?? false;
  static String get themeMode => _prefs?.getString('theme_mode') ?? 'system';
  static String get accentColorSetting =>
      _prefs?.getString('accent_color_setting') ?? 'system';
  static bool get launchAtLogin =>
      _prefs?.getBool('launch_at_login') ?? true;
  static bool get keepInBackground =>
      _prefs?.getBool('keep_in_background') ?? true;
  static bool get menuBarEnabled =>
      _prefs?.getBool('menu_bar_enabled') ?? true;
  static bool? _inMemoryDesktopSidebarCollapsed;
  static bool get desktopSidebarCollapsed =>
      _prefs?.getBool('desktop_sidebar_collapsed') ??
      _inMemoryDesktopSidebarCollapsed ??
      false;

  // Browser Extension: Default true (enabled on macOS).
  static bool get browserExtensionEnabled =>
      _prefs?.getBool('browser_extension_enabled') ?? true;
  static set browserExtensionEnabled(bool v) =>
      _prefs?.setBool('browser_extension_enabled', v);

  // Capture & Autofill policy:
  // - Insecure (non-HTTPS) captures are off by default.
  // - Blacklist blocks capture & autofill for matching domains/app packages.
  static bool? _inMemoryAllowInsecureCaptures;
  static List<String>? _inMemoryCaptureBlacklist;

  static bool get allowInsecureCaptures =>
      _prefs?.getBool('allow_insecure_captures') ??
      _inMemoryAllowInsecureCaptures ??
      false;
  static set allowInsecureCaptures(bool v) {
    _inMemoryAllowInsecureCaptures = v;
    _prefs?.setBool('allow_insecure_captures', v);
  }

  static List<String> get captureBlacklist => List<String>.unmodifiable(
    _prefs?.getStringList('capture_blacklist') ??
        _inMemoryCaptureBlacklist ??
        const <String>[],
  );
  static set captureBlacklist(List<String> entries) {
    final cleaned = entries
        .map(normalizeBlacklistEntry)
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    _inMemoryCaptureBlacklist = cleaned;
    _prefs?.setStringList('capture_blacklist', cleaned);
  }

  static String normalizeBlacklistEntry(String raw) {
    var s = raw.trim().toLowerCase();
    if (s.isEmpty) return '';
    if (s.contains('://')) {
      final uri = Uri.tryParse(s);
      if (uri != null && uri.host.isNotEmpty) {
        s = uri.host.toLowerCase();
      } else {
        s = s.substring(s.indexOf('://') + 3).split('/').first;
      }
    } else {
      s = s.split('/').first;
    }
    if (s.startsWith('www.')) s = s.substring(4);
    return s;
  }

  static bool isDomainBlacklisted(String? domainOrUrl) {
    if (domainOrUrl == null || domainOrUrl.trim().isEmpty) return false;
    final list = captureBlacklist;
    if (list.isEmpty) return false;
    final host = normalizeBlacklistEntry(domainOrUrl);
    if (host.isEmpty) return false;
    for (final blocked in list) {
      if (host == blocked || host.endsWith('.$blocked')) return true;
    }
    return false;
  }

  static bool isUrlAllowedForCapture(String? rawUrl, {String? domain}) {
    if (isDomainBlacklisted(rawUrl) || isDomainBlacklisted(domain)) {
      return false;
    }
    if (!allowInsecureCaptures && rawUrl != null) {
      final lower = rawUrl.trim().toLowerCase();
      if (lower.startsWith('http://')) {
        return false;
      }
    }
    return true;
  }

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
  static String get syncDevicePrivateKey => _inMemorySyncDevicePrivateKey ?? '';
  static String get syncIdentityPrivateKey =>
      _inMemorySyncIdentityPrivateKey ?? '';
  static String get syncVaultKey => _inMemorySyncVaultKey ?? '';
  static bool get syncRegisteredOnServer =>
      _prefs?.getBool('sync_registered_on_server') ??
      _inMemorySyncRegisteredOnServer ??
      false;
  static int? get syncLastSyncedAt =>
      _inMemorySyncLastSyncedAt ?? _prefs?.getInt('sync_last_synced_at');
  static int get syncWatermarkSeq =>
      _inMemorySyncWatermarkSeq ?? _prefs?.getInt('sync_watermark_seq') ?? 0;
  static bool get syncInitialSeeded =>
      _prefs?.getBool('sync_initial_seeded') ??
      _inMemorySyncInitialSeeded ??
      false;

  static set clipboardTimeout(int v) => _prefs?.setInt('clipboard_timeout', v);
  static set autoLockTimeout(int v) => _prefs?.setInt('auto_lock_timeout', v);
  static set flagSecure(bool v) => _prefs?.setBool('flag_secure', v);
  static set lockOnScreenLock(bool v) =>
      _prefs?.setBool('lock_on_screen_lock', v);
  static set lockOnWindowClose(bool v) =>
      _prefs?.setBool('lock_on_window_close', v);
  static set localOnlyClipboard(bool v) =>
      _prefs?.setBool('local_only_clipboard', v);
  static set websiteIcons(bool v) => _prefs?.setBool('website_icons', v);
  static set themeMode(String v) => _prefs?.setString('theme_mode', v);
  static set accentColorSetting(String v) =>
      _prefs?.setString('accent_color_setting', v);
  static set launchAtLogin(bool v) => _prefs?.setBool('launch_at_login', v);
  static set keepInBackground(bool v) =>
      _prefs?.setBool('keep_in_background', v);
  static set menuBarEnabled(bool v) =>
      _prefs?.setBool('menu_bar_enabled', v);
  static set desktopSidebarCollapsed(bool v) {
    _inMemoryDesktopSidebarCollapsed = v;
    _prefs?.setBool('desktop_sidebar_collapsed', v);
  }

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
    return _updateSyncSecret(
      'sync_device_private_key',
      v,
      () => _inMemorySyncDevicePrivateKey,
      (value) => _inMemorySyncDevicePrivateKey = value,
    );
  }

  static Future<bool> setSyncIdentityPrivateKeySecure(String v) async {
    return _updateSyncSecret(
      'sync_identity_private_key',
      v,
      () => _inMemorySyncIdentityPrivateKey,
      (value) => _inMemorySyncIdentityPrivateKey = value,
    );
  }

  static Future<bool> setSyncVaultKeySecure(String v) async {
    return _updateSyncSecret(
      'sync_vault_key',
      v,
      () => _inMemorySyncVaultKey,
      (value) => _inMemorySyncVaultKey = value,
    );
  }

  static Future<bool> _updateSyncSecret(
    String name,
    String value,
    String? Function() read,
    void Function(String?) write,
  ) async {
    final previous = read();
    write(value.isEmpty ? null : value);
    try {
      await _persistSyncSecrets();
      return true;
    } catch (e) {
      write(previous);
      debugPrint(
        '[SettingsStore] Failed to persist $name in the unlocked vault: $e',
      );
      SyncEngine.instance.stateNotifier.value = SyncState.error;
      return false;
    }
  }

  static Future<void> _persistSyncSecrets() async {
    final writeOverride = syncSecretsWriteOverride;
    if (writeOverride != null) {
      final secrets = <String, String>{
        'device_private_key': _inMemorySyncDevicePrivateKey ?? '',
        'identity_private_key': _inMemorySyncIdentityPrivateKey ?? '',
        'vault_key': _inMemorySyncVaultKey ?? '',
      };
      await writeOverride(utf8.encode(jsonEncode(secrets)));
    } else if (!RustLib.instance.initialized) {
      throw StateError('Rust vault is not initialized.');
    } else {
      final secrets = <String, String>{
        'device_private_key': _inMemorySyncDevicePrivateKey ?? '',
        'identity_private_key': _inMemorySyncIdentityPrivateKey ?? '',
        'vault_key': _inMemorySyncVaultKey ?? '',
      };
      if (secrets.values.every((value) => value.isEmpty)) {
        await rust.syncSecretsClear();
      } else {
        await rust.syncSecretsSet(secrets: utf8.encode(jsonEncode(secrets)));
      }
    }
    await _purgeLegacySyncSecrets();
  }

  static Future<void> _purgeLegacySyncSecrets() async {
    for (final name in [
      'sync_device_private_key',
      'sync_identity_private_key',
      'sync_vault_key',
    ]) {
      final removed = await SecureStorageService.instance.delete(name);
      if (!removed) {
        debugPrint(
          '[SettingsStore] Could not remove legacy $name from secure storage after DEK-encrypted migration.',
        );
        SyncEngine.instance.stateNotifier.value = SyncState.error;
      }
      await _prefs?.remove(name);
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
      unawaited(
        rust.syncMetaSetWatermark(watermarkSeq: v).catchError((Object e) {
          debugPrint(
            '[SettingsStore] Failed to persist sync watermark to SQLite: $e',
          );
        }),
      );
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

  /// Load non-secret settings before [runApp]. Sync keys remain unavailable
  /// until [loadSecureKeys] is called after a successful vault unlock.
  static Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    final prefsWatermark = _prefs?.getInt('sync_watermark_seq');
    _inMemorySyncWatermarkSeq = prefsWatermark;

    // Reconcile SQLite and SharedPreferences watermarks using SQLite as
    // the authoritative store when initialized, while preserving monotonic
    // advancement if SharedPreferences is ahead.
    if (RustLib.instance.initialized) {
      try {
        final dbWatermark = (await rust.syncMetaGetWatermark()).toInt();
        final resolved =
            prefsWatermark != null && prefsWatermark > dbWatermark
            ? prefsWatermark
            : dbWatermark;
        _inMemorySyncWatermarkSeq = resolved;
        await _prefs?.setInt('sync_watermark_seq', resolved);
        if (dbWatermark != resolved) {
          await rust.syncMetaSetWatermark(watermarkSeq: resolved);
        }
      } catch (e) {
        debugPrint(
          '[SettingsStore] Could not read SQLite watermark during init: $e',
        );
      }
    }
  }

  /// Clears sensitive plaintext key material from Dart memory when the vault locks
  /// or when switching accounts.
  static void clearSensitiveCaches() {
    _inMemorySyncDevicePrivateKey = null;
    _inMemorySyncIdentityPrivateKey = null;
    _inMemorySyncVaultKey = null;
  }

  /// Loads DEK-encrypted sync secrets after vault unlock, migrating legacy
  /// Keystore/preferences copies into the vault on first use.
  static Future<void> loadSecureKeys() async {
    if (syncSecretsReadOverride == null && !RustLib.instance.initialized) {
      throw StateError('Rust vault is not initialized.');
    }
    final stored = syncSecretsReadOverride != null
        ? await syncSecretsReadOverride!()
        : await rust.syncSecretsGet();
    if (stored != null) {
      final payload = jsonDecode(utf8.decode(stored)) as Map<String, dynamic>;
      _inMemorySyncDevicePrivateKey = payload['device_private_key'] as String?;
      _inMemorySyncIdentityPrivateKey =
          payload['identity_private_key'] as String?;
      _inMemorySyncVaultKey = payload['vault_key'] as String?;
      await _purgeLegacySyncSecrets();
      return;
    }

    final legacy = <String, String>{
      'device_private_key':
          await SecureStorageService.instance.read('sync_device_private_key') ??
          _prefs?.getString('sync_device_private_key') ??
          '',
      'identity_private_key':
          await SecureStorageService.instance.read(
            'sync_identity_private_key',
          ) ??
          _prefs?.getString('sync_identity_private_key') ??
          '',
      'vault_key':
          await SecureStorageService.instance.read('sync_vault_key') ??
          _prefs?.getString('sync_vault_key') ??
          '',
    };
    if (legacy.values.any((value) => value.isNotEmpty)) {
      _inMemorySyncDevicePrivateKey = legacy['device_private_key'];
      _inMemorySyncIdentityPrivateKey = legacy['identity_private_key'];
      _inMemorySyncVaultKey = legacy['vault_key'];
      await _persistSyncSecrets();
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
