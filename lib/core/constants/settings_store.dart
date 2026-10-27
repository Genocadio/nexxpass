import 'package:shared_preferences/shared_preferences.dart';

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
  static bool? _inMemorySyncRegisteredOnServer;
  static int? _inMemorySyncLastSyncedAt;
  static int? _inMemorySyncWatermarkSeq;
  static bool? _inMemorySyncInitialSeeded;

  static const String defaultSyncServerUrl = 'https://pass.nexxserve.dev';

  static bool get syncEnabled =>
      _prefs?.getBool('sync_enabled') ?? _inMemorySyncEnabled ?? false;
  static String get syncServerUrl {
    final configured =
        _prefs?.getString('sync_server_url') ?? _inMemorySyncServerUrl;
    if (configured == null || configured.trim().isEmpty) {
      return defaultSyncServerUrl;
    }
    final trimmed = configured.trim();
    if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
      return defaultSyncServerUrl;
    }
    return trimmed;
  }
  static String get syncAccountId =>
      _prefs?.getString('sync_account_id') ?? _inMemorySyncAccountId ?? '';
  static String get syncDeviceId =>
      _prefs?.getString('sync_device_id') ?? _inMemorySyncDeviceId ?? '';
  static String get syncDevicePrivateKey =>
      _prefs?.getString('sync_device_private_key') ??
      _inMemorySyncDevicePrivateKey ??
      '';
  static String get syncIdentityPrivateKey =>
      _prefs?.getString('sync_identity_private_key') ??
      _inMemorySyncIdentityPrivateKey ??
      '';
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
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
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

  static set syncDevicePrivateKey(String v) {
    _inMemorySyncDevicePrivateKey = v;
    _prefs?.setString('sync_device_private_key', v);
  }

  static set syncIdentityPrivateKey(String v) {
    _inMemorySyncIdentityPrivateKey = v;
    _prefs?.setString('sync_identity_private_key', v);
  }

  static set syncRegisteredOnServer(bool v) {
    _inMemorySyncRegisteredOnServer = v;
    _prefs?.setBool('sync_registered_on_server', v);
  }

  static set syncWatermarkSeq(int v) {
    _inMemorySyncWatermarkSeq = v;
    _prefs?.setInt('sync_watermark_seq', v);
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
    }
  }

  /// Load from disk.  Call once in [main] before [runApp].
  static Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
  }
}
