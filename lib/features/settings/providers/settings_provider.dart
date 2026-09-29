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
    StateNotifierProvider<PersistedNotifier<int>, int>((ref) =>          PersistedNotifier<int>(
          SettingsStore.clipboardTimeout,
          (v) => SettingsStore.clipboardTimeout = v,
        ));

/// Auto-lock inactivity timeout in seconds (default 120 = 2 min).
/// Persisted to SharedPreferences.
final autoLockTimeoutProvider =
    StateNotifierProvider<PersistedNotifier<int>, int>((ref) =>
        PersistedNotifier<int>(
          SettingsStore.autoLockTimeout,
          (v) => SettingsStore.autoLockTimeout = v,
        ));

/// Whether FLAG_SECURE is enabled (blocks screenshots). Default: ON.
/// Persisted to SharedPreferences.
final flagSecureEnabledProvider =
    StateNotifierProvider<PersistedNotifier<bool>, bool>((ref) =>
        PersistedNotifier<bool>(
          SettingsStore.flagSecure,
          (v) => SettingsStore.flagSecure = v,
        ));

/// Whether to fetch and display website favicons for vault entries. Default: ON.
/// Persisted to SharedPreferences.
final websiteIconsEnabledProvider =
    StateNotifierProvider<PersistedNotifier<bool>, bool>((ref) =>
        PersistedNotifier<bool>(
          SettingsStore.websiteIcons,
          (v) => SettingsStore.websiteIcons = v,
        ));

