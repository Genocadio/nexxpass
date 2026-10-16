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

  static set clipboardTimeout(int v) => _prefs?.setInt('clipboard_timeout', v);
  static set autoLockTimeout(int v) => _prefs?.setInt('auto_lock_timeout', v);
  static set flagSecure(bool v) => _prefs?.setBool('flag_secure', v);
  static set websiteIcons(bool v) => _prefs?.setBool('website_icons', v);
  static set themeMode(String v) => _prefs?.setString('theme_mode', v);

  /// Load from disk.  Call once in [main] before [runApp].
  static Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
  }
}
