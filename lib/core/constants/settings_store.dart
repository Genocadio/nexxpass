import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../services/secure_storage_service.dart';
import '../../services/sync/sync_engine.dart';
import '../rust/api/core.dart' as rust;
import '../rust/frb_generated.dart';

/// Explicit state for the one-time local-vault-to-outbox seeding step.
///
/// Counters alone cannot distinguish "fresh device" (`0/0`) from
/// "done with no local items" or "interrupted midway", so the decision to
/// consult server metadata and seed must use this state instead.
enum SyncSeedState { needed, inProgress, done }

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
  /// Sentinel for [autoLockTimeout]: stay unlocked until the OS/device locks.
  static const int autoLockOnDeviceLock = -2;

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
  static bool get launchAtLogin => _prefs?.getBool('launch_at_login') ?? true;
  static bool get keepInBackground =>
      _prefs?.getBool('keep_in_background') ?? true;
  static bool get menuBarEnabled => _prefs?.getBool('menu_bar_enabled') ?? true;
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

  // Browser access mode: 'off' | 'ask' | 'allow_all' | 'custom'.
  static String? _inMemoryBrowserAccessMode;
  static String? get browserAccessMode =>
      _prefs?.getString('browser_access_mode') ?? _inMemoryBrowserAccessMode;
  static set browserAccessMode(String? v) {
    _inMemoryBrowserAccessMode = v;
    if (v == null) {
      _prefs?.remove('browser_access_mode');
    } else {
      _prefs?.setString('browser_access_mode', v);
    }
  }

  // Per-browser access override: browserKey -> 'allow' | 'ask' | 'block'.
  static Map<String, String>? _inMemoryBrowserPolicies;
  static Map<String, String> get browserPolicies {
    final raw = _prefs?.getString('browser_access_policies');
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          return decoded.map(
            (k, v) => MapEntry(k.toString(), v.toString()),
          );
        }
      } catch (_) {}
    }
    return Map<String, String>.from(
      _inMemoryBrowserPolicies ?? const <String, String>{},
    );
  }

  static set browserPolicies(Map<String, String> value) {
    final copy = Map<String, String>.from(value);
    _inMemoryBrowserPolicies = copy;
    _prefs?.setString('browser_access_policies', jsonEncode(copy));
  }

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
    final cleaned =
        entries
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
  static SyncSeedState? _inMemorySyncSeedState;
  static int? _inMemorySyncSeedProgress;
  static int? _inMemorySyncSeedTotal;
  static int? _inMemorySyncPullProgress;
  static int? _inMemorySyncPullTotal;
  static String? _inMemorySyncPullContinuationToken;
  static String? _inMemorySyncProgressStage;
  static String? _inMemorySyncAccountCreatedAt;
  static String? _inMemorySyncDeviceCreatedAt;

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
  static String get syncAccountCreatedAt =>
      _prefs?.getString('sync_account_created_at') ??
      _inMemorySyncAccountCreatedAt ??
      '';
  static String get syncDeviceCreatedAt =>
      _prefs?.getString('sync_device_created_at') ??
      _inMemorySyncDeviceCreatedAt ??
      '';
  static bool get syncInitialSeeded =>
      _prefs?.getBool('sync_initial_seeded') ??
      _inMemorySyncInitialSeeded ??
      false;
  static SyncSeedState get syncSeedState {
    // Legacy callers/tests may set `syncInitialSeeded` directly; that remains
    // authoritative so an existing installation never re-seeds.
    if (syncInitialSeeded) return SyncSeedState.done;

    final cached = _inMemorySyncSeedState;
    if (cached != null) return cached;
    final stored = _prefs?.getString('sync_seed_state');
    if (stored != null) {
      return SyncSeedState.values.firstWhere(
        (state) => state.name == stored,
        orElse: () => SyncSeedState.needed,
      );
    }
    if (syncSeedProgress > 0 && syncSeedProgress < syncSeedTotal) {
      return SyncSeedState.inProgress;
    }
    return SyncSeedState.needed;
  }

  static int get syncSeedProgress =>
      _prefs?.getInt('sync_seed_progress') ?? _inMemorySyncSeedProgress ?? 0;
  static int get syncSeedTotal =>
      _prefs?.getInt('sync_seed_total') ?? _inMemorySyncSeedTotal ?? 0;
  static int get syncPullProgress =>
      _inMemorySyncPullProgress ??
      _prefs?.getInt('sync_pull_progress') ??
      0;
  static int get syncPullTotal =>
      _prefs?.getInt('sync_pull_total') ?? _inMemorySyncPullTotal ?? 0;
  static String get syncPullContinuationToken =>
      _inMemorySyncPullContinuationToken ??
      _prefs?.getString('sync_pull_continuation_token') ??
      '';
  static String get syncProgressStage =>
      _prefs?.getString('sync_progress_stage') ??
      _inMemorySyncProgressStage ??
      'idle';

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
  static set menuBarEnabled(bool v) => _prefs?.setBool('menu_bar_enabled', v);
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

  static set syncAccountCreatedAt(String value) {
    _inMemorySyncAccountCreatedAt = value;
    _prefs?.setString('sync_account_created_at', value);
  }

  static set syncDeviceCreatedAt(String value) {
    _inMemorySyncDeviceCreatedAt = value;
    _prefs?.setString('sync_device_created_at', value);
  }

  static set syncInitialSeeded(bool v) {
    _inMemorySyncInitialSeeded = v;
    _prefs?.setBool('sync_initial_seeded', v);
  }

  static set syncSeedState(SyncSeedState value) {
    _inMemorySyncSeedState = value;
    _prefs?.setString('sync_seed_state', value.name);
    // Keep the legacy flag in sync for older code paths and installs.
    syncInitialSeeded = value == SyncSeedState.done;
    if (RustLib.instance.initialized) {
      unawaited(
        rust
            .syncMetaSetSeedState(seedState: value.name)
            .catchError((Object e) {
              debugPrint(
                '[SettingsStore] Failed to persist sync seed state to SQLite: $e',
              );
            }),
      );
    }
  }

  static set syncSeedProgress(int value) {
    _inMemorySyncSeedProgress = value;
    _prefs?.setInt('sync_seed_progress', value);
  }

  static set syncSeedTotal(int value) {
    _inMemorySyncSeedTotal = value;
    _prefs?.setInt('sync_seed_total', value);
  }

  static set syncPullProgress(int value) {
    _inMemorySyncPullProgress = value;
    _prefs?.setInt('sync_pull_progress', value);
  }

  static set syncPullTotal(int value) {
    _inMemorySyncPullTotal = value;
    _prefs?.setInt('sync_pull_total', value);
  }

  static set syncPullContinuationToken(String value) {
    _inMemorySyncPullContinuationToken = value;
    if (value.isEmpty) {
      _prefs?.remove('sync_pull_continuation_token');
    } else {
      _prefs?.setString('sync_pull_continuation_token', value);
    }
  }

  static set syncProgressStage(String value) {
    _inMemorySyncProgressStage = value;
    _prefs?.setString('sync_progress_stage', value);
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

    // P0-6: migrate legacy SharedPreferences sync state into SQLite once and
    // treat SQLite as authoritative afterwards. SharedPreferences stays as a
    // read-through cache for fast synchronous UI reads, never as the source of
    // truth after a crash.
    if (RustLib.instance.initialized) {
      try {
        final prefsProgress = _prefs?.getInt('sync_pull_progress') ?? 0;
        final prefsToken =
            _prefs?.getString('sync_pull_continuation_token') ?? '';
        final prefsSeed =
            _prefs?.getString('sync_seed_state') ??
            ((_prefs?.getBool('sync_initial_seeded') ?? false)
                ? SyncSeedState.done.name
                : SyncSeedState.needed.name);
        await rust.syncStateMigrateFromPrefs(
          watermarkSeq: prefsWatermark ?? 0,
          pullCheckpointSeq: 0,
          pullContinuationToken: prefsToken,
          pullProgress: prefsProgress,
          syncSeedState: prefsSeed,
        );
        final snapshot = await rust.syncStateGet();
        final watermark = snapshot.watermarkSeq.toInt();
        _inMemorySyncWatermarkSeq = watermark;
        await _prefs?.setInt('sync_watermark_seq', watermark);
        _inMemorySyncPullProgress = snapshot.pullProgress.toInt();
        await _prefs?.setInt('sync_pull_progress', snapshot.pullProgress.toInt());
        final token = snapshot.pullContinuationToken;
        _inMemorySyncPullContinuationToken = token.isEmpty ? null : token;
        if (token.isEmpty) {
          await _prefs?.remove('sync_pull_continuation_token');
        } else {
          await _prefs?.setString('sync_pull_continuation_token', token);
        }
        final seed = SyncSeedState.values.firstWhere(
          (state) => state.name == snapshot.syncSeedState,
          orElse: () => SyncSeedState.needed,
        );
        _inMemorySyncSeedState = seed;
        await _prefs?.setString('sync_seed_state', seed.name);
        if (seed == SyncSeedState.done) {
          _inMemorySyncInitialSeeded = true;
          await _prefs?.setBool('sync_initial_seeded', true);
        }
        if (snapshot.lastSyncedAt.toInt() > 0) {
          _inMemorySyncLastSyncedAt = snapshot.lastSyncedAt.toInt();
          await _prefs?.setInt(
            'sync_last_synced_at',
            snapshot.lastSyncedAt.toInt(),
          );
        }
      } catch (e) {
        debugPrint(
          '[SettingsStore] Could not migrate sync state into SQLite: $e',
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
    _inMemorySyncSeedState = null;
    _inMemorySyncSeedProgress = null;
    _inMemorySyncSeedTotal = null;
    _inMemorySyncPullProgress = null;
    _inMemorySyncPullTotal = null;
    _inMemorySyncPullContinuationToken = null;
    _inMemorySyncProgressStage = null;
    _inMemorySyncAccountCreatedAt = null;
    _inMemorySyncDeviceCreatedAt = null;
    _inMemorySyncLastSyncedAt = null;
  }
}
