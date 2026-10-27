import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/settings_store.dart';

/// A [StateNotifier] that persists every state change to [SettingsStore].
///
/// Reads its initial value from the store (synchronous, pre-loaded in [main]).
/// The setter writes to the in-memory state AND to SharedPreferences.
class PersistedNotifier<T> extends StateNotifier<T> {
  PersistedNotifier(super.initial, this._writer);
  final void Function(T) _writer;

  @override
  set state(T value) {
    super.state = value;
    _writer(value);
  }
}

/// Clipboard auto-clear timeout in seconds (minimum 10, default 30).
/// Persisted to SharedPreferences.
final clipboardTimeoutProvider =
    StateNotifierProvider<PersistedNotifier<int>, int>(
      (ref) => PersistedNotifier<int>(
        SettingsStore.clipboardTimeout,
        (v) => SettingsStore.clipboardTimeout = v,
      ),
    );

/// Auto-lock inactivity timeout in seconds (default 120 = 2 min).
/// Persisted to SharedPreferences.
final autoLockTimeoutProvider =
    StateNotifierProvider<PersistedNotifier<int>, int>(
      (ref) => PersistedNotifier<int>(
        SettingsStore.autoLockTimeout,
        (v) => SettingsStore.autoLockTimeout = v,
      ),
    );

/// Whether FLAG_SECURE is enabled (blocks screenshots). Default: ON.
/// Persisted to SharedPreferences.
final flagSecureEnabledProvider =
    StateNotifierProvider<PersistedNotifier<bool>, bool>(
      (ref) => PersistedNotifier<bool>(
        SettingsStore.flagSecure,
        (v) => SettingsStore.flagSecure = v,
      ),
    );

/// Unlock throttling: consecutive failed unlock attempts allowed before a delay
/// begins. Rust owns this value (`vault::throttle`); the setting screen mirrors
/// it for display and re-reads it after every write, because Rust clamps.
final unlockFreeAttemptsProvider = StateProvider<int>((ref) => 3);

/// Unlock throttling: ceiling for the exponential backoff, in seconds.
/// Default 300 (5 minutes). Mirror semantics as above.
final unlockMaxDelaySecsProvider = StateProvider<int>((ref) => 300);

/// Whether to fetch and display website favicons for vault entries. Default:
/// OFF — the fetch goes to Google's public favicon service, so it is opt-in.
/// Persisted to SharedPreferences.
final websiteIconsEnabledProvider =
    StateNotifierProvider<PersistedNotifier<bool>, bool>(
      (ref) => PersistedNotifier<bool>(
        SettingsStore.websiteIcons,
        (v) => SettingsStore.websiteIcons = v,
      ),
    );

/// Theme mode (system, dark, or light). Persisted to SharedPreferences.
final themeModeProvider =
    StateNotifierProvider<PersistedNotifier<ThemeMode>, ThemeMode>(
      (ref) => PersistedNotifier<ThemeMode>(
        _parseThemeMode(SettingsStore.themeMode),
        (v) => SettingsStore.themeMode = _themeModeToString(v),
      ),
    );

ThemeMode _parseThemeMode(String raw) {
  switch (raw) {
    case 'dark':
      return ThemeMode.dark;
    case 'light':
      return ThemeMode.light;
    case 'system':
    default:
      return ThemeMode.system;
  }
}

String _themeModeToString(ThemeMode mode) {
  switch (mode) {
    case ThemeMode.dark:
      return 'dark';
    case ThemeMode.light:
      return 'light';
    case ThemeMode.system:
      return 'system';
  }
}

/// Whether Cloud Backup & Sync is enabled. Default: OFF (100% local-only vault).
/// Persisted to SharedPreferences.
final syncEnabledProvider =
    StateNotifierProvider<PersistedNotifier<bool>, bool>(
      (ref) => PersistedNotifier<bool>(
        SettingsStore.syncEnabled,
        (v) => SettingsStore.syncEnabled = v,
      ),
    );

/// Active sync server URL. Default: 'https://pass.nexxserve.dev'.
/// Persisted to SharedPreferences.
final syncServerUrlProvider =
    StateNotifierProvider<PersistedNotifier<String>, String>(
      (ref) => PersistedNotifier<String>(
        SettingsStore.syncServerUrl,
        (v) => SettingsStore.syncServerUrl = v,
      ),
    );

/// Timestamp (milliseconds since epoch) of last successful sync.
final syncLastSyncedAtProvider =
    StateProvider<int?>((ref) => SettingsStore.syncLastSyncedAt);

