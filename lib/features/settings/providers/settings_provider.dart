import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/settings_store.dart';
import '../../../services/system_theme_service.dart';
import '../../../core/utils/platform_ui.dart';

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

  /// Updates the state when notified by a native OS channel without re-invoking [_writer].
  void syncFromNative(T value, void Function(T) storeWriter) {
    if (super.state != value) {
      storeWriter(value);
      super.state = value;
    }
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

/// Whether the vault locks automatically when the macOS screen locks or sleeps.
/// Default: ON. Persisted to SharedPreferences.
final lockOnScreenLockProvider =
    StateNotifierProvider<PersistedNotifier<bool>, bool>(
      (ref) => PersistedNotifier<bool>(
        SettingsStore.lockOnScreenLock,
        (v) => SettingsStore.lockOnScreenLock = v,
      ),
    );

/// Whether closing the main macOS window (⌘W) immediately locks the vault.
/// Default: OFF. Persisted to SharedPreferences.
final lockOnWindowCloseProvider =
    StateNotifierProvider<PersistedNotifier<bool>, bool>(
      (ref) => PersistedNotifier<bool>(
        SettingsStore.lockOnWindowClose,
        (v) => SettingsStore.lockOnWindowClose = v,
      ),
    );

/// Whether copied secrets on macOS are restricted to the local Mac only
/// (`NSPasteboard.ContentsOptions.currentHostOnly`), blocking Universal Clipboard / Handoff.
/// Default: ON. Persisted to SharedPreferences.
final localOnlyClipboardProvider =
    StateNotifierProvider<PersistedNotifier<bool>, bool>(
      (ref) => PersistedNotifier<bool>(
        SettingsStore.localOnlyClipboard,
        (v) => SettingsStore.localOnlyClipboard = v,
      ),
    );

/// Android autofill: copy a login's 2FA code after it is filled.
final autofillCopyTotpProvider =
    StateNotifierProvider<PersistedNotifier<bool>, bool>(
      (ref) => PersistedNotifier<bool>(
        SettingsStore.autofillCopyTotp,
        (v) => SettingsStore.autofillCopyTotp = v,
      ),
    );

/// Order suggestions by use (this device only, sealed in the vault).
final trackUsageProvider = StateNotifierProvider<PersistedNotifier<bool>, bool>(
  (ref) => PersistedNotifier<bool>(
    SettingsStore.trackUsage,
    (v) => SettingsStore.trackUsage = v,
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

/// Accent color setting (system, blue, purple, etc.). Persisted to SharedPreferences.
final accentColorSettingProvider =
    StateNotifierProvider<PersistedNotifier<String>, String>(
      (ref) => PersistedNotifier<String>(
        SettingsStore.accentColorSetting,
        (v) => SettingsStore.accentColorSetting = v,
      ),
    );

/// Whether credential capture is permitted on plain HTTP (non-HTTPS) links.
final allowInsecureCapturesProvider =
    StateNotifierProvider<PersistedNotifier<bool>, bool>(
      (ref) => PersistedNotifier<bool>(
        SettingsStore.allowInsecureCaptures,
        (v) => SettingsStore.allowInsecureCaptures = v,
      ),
    );

/// Domains and app package IDs excluded from credential capture and autofill.
/// Follows [SettingsStore.captureBlacklistChanges], so a site blocked from a
/// save prompt appears here even while the settings screen is open.
final captureBlacklistProvider =
    StateNotifierProvider<PersistedNotifier<List<String>>, List<String>>((ref) {
      final notifier = PersistedNotifier<List<String>>(
        SettingsStore.captureBlacklist,
        (v) => SettingsStore.captureBlacklist = v,
      );
      final changes = SettingsStore.captureBlacklistChanges;
      void follow() => notifier.syncFromNative(changes.value, (_) {});
      changes.addListener(follow);
      ref.onDispose(() => changes.removeListener(follow));
      return notifier;
    });

/// Live native macOS system accent color listener.
final macOsLiveAccentColorProvider = StateProvider<Color?>((ref) {
  final notifier = SystemThemeService.macOsSystemAccentColor;
  void listener() {
    ref.controller.state = notifier.value;
  }

  notifier.addListener(listener);
  ref.onDispose(() => notifier.removeListener(listener));
  return notifier.value;
});

/// Whether system AutoFill can be offered: always off macOS; on macOS only
/// in a team-signed copy (docs/macos-no-devlicense.md). Keyed on the
/// platform the interface is drawn for (the host OS in the app), so tests
/// of the Mac interface behave the same on any machine.
final systemAutofillAvailableProvider = Provider<bool>((ref) {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) return true;
  return ref.watch(_macTeamSignedProvider);
});

/// Whether Touch ID unlock can be turned on: always off macOS; on macOS in
/// a team-signed copy, or a Debug build (which keeps its own key store).
final biometricUnlockAvailableProvider = Provider<bool>((ref) {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) return true;
  return ref.watch(_macTeamSignedProvider) || ref.watch(_macDebugBuildProvider);
});

final _macTeamSignedProvider = _notifierProvider(
  SystemThemeService.macTeamSigned,
);
final _macDebugBuildProvider = _notifierProvider(
  SystemThemeService.macDebugBuild,
);

StateProvider<bool> _notifierProvider(ValueNotifier<bool> notifier) =>
    StateProvider<bool>((ref) {
      void listener() => ref.controller.state = notifier.value;
      notifier.addListener(listener);
      ref.onDispose(() => notifier.removeListener(listener));
      return notifier.value;
    });

/// Resolves a named color token string to a concrete [Color].
Color resolveAccentColor(String setting, {bool isMac = false}) {
  switch (setting.toLowerCase()) {
    case 'blue':
      return const Color(0xFF007AFF);
    case 'purple':
      return const Color(0xFFAF52DE);
    case 'pink':
      return const Color(0xFFFF2D55);
    case 'red':
      return const Color(0xFFFF3B30);
    case 'orange':
      return const Color(0xFFFF9500);
    case 'yellow':
      return const Color(0xFFFFCC00);
    case 'green':
      return const Color(0xFF34C759);
    case 'graphite':
      return const Color(0xFF8E8E93);
    case 'obsidian':
    case 'monochrome':
      return const Color(0xFF111114);
    case 'system':
      return isMac ? const Color(0xFF007AFF) : const Color(0xFF111114);
    default:
      return const Color(0xFF111114);
  }
}

/// Current resolved accent color used by the app theme.
final accentColorProvider = Provider<Color>((ref) {
  final setting = ref.watch(accentColorSettingProvider);
  final isMac = isMacOSUi;

  if (setting == 'system') {
    if (isMac) {
      final liveColor = ref.watch(macOsLiveAccentColorProvider);
      return liveColor ?? SystemThemeService.defaultMacOsAccentColor;
    } else {
      return SystemThemeService.defaultMonochromeAccentColor;
    }
  }

  return resolveAccentColor(setting, isMac: isMac);
});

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
final syncLastSyncedAtProvider = StateProvider<int?>(
  (ref) => SettingsStore.syncLastSyncedAt,
);

/// Whether NexxPass opens automatically at login on macOS (SMAppService / LaunchAgent).
/// Default: ON. Synced bidirectionally with the native macOS Menu Bar & Login Items.
final launchAtLoginProvider =
    StateNotifierProvider<PersistedNotifier<bool>, bool>((ref) {
      final notifier = PersistedNotifier<bool>(SettingsStore.launchAtLogin, (
        v,
      ) {
        SettingsStore.launchAtLogin = v;
        SystemThemeService.setLaunchAtLogin(v);
      });
      void nativeListener() {
        notifier.syncFromNative(
          SystemThemeService.launchAtLoginNotifier.value,
          (v) => SettingsStore.launchAtLogin = v,
        );
      }

      SystemThemeService.launchAtLoginNotifier.addListener(nativeListener);
      ref.onDispose(
        () => SystemThemeService.launchAtLoginNotifier.removeListener(
          nativeListener,
        ),
      );
      return notifier;
    });

/// Whether NexxPass stays running stably in the background on macOS when the main
/// window is closed (prevents macOS App Nap so Menu Bar Quick Access, AutoFill IPC,
/// and Cloud Sync stay responsive). Default: ON.
final keepInBackgroundProvider =
    StateNotifierProvider<PersistedNotifier<bool>, bool>((ref) {
      final notifier = PersistedNotifier<bool>(SettingsStore.keepInBackground, (
        v,
      ) {
        SettingsStore.keepInBackground = v;
        SystemThemeService.setKeepInBackground(v);
      });
      void nativeListener() {
        notifier.syncFromNative(
          SystemThemeService.keepInBackgroundNotifier.value,
          (v) => SettingsStore.keepInBackground = v,
        );
      }

      SystemThemeService.keepInBackgroundNotifier.addListener(nativeListener);
      ref.onDispose(
        () => SystemThemeService.keepInBackgroundNotifier.removeListener(
          nativeListener,
        ),
      );
      return notifier;
    });

/// Whether NexxPass shows its Quick Access icon in the macOS Menu Bar.
/// Default: ON. Synced bidirectionally with the native `NSStatusItem`.
final menuBarEnabledProvider =
    StateNotifierProvider<PersistedNotifier<bool>, bool>((ref) {
      final notifier = PersistedNotifier<bool>(SettingsStore.menuBarEnabled, (
        v,
      ) {
        SettingsStore.menuBarEnabled = v;
        SystemThemeService.setMenuBarEnabled(v);
      });
      void nativeListener() {
        notifier.syncFromNative(
          SystemThemeService.menuBarEnabledNotifier.value,
          (v) => SettingsStore.menuBarEnabled = v,
        );
      }

      SystemThemeService.menuBarEnabledNotifier.addListener(nativeListener);
      ref.onDispose(
        () => SystemThemeService.menuBarEnabledNotifier.removeListener(
          nativeListener,
        ),
      );
      return notifier;
    });

/// Browser extension support enabled (macOS only). Default: ON.
/// Persisted to SharedPreferences.
final browserExtensionEnabledProvider =
    StateNotifierProvider<PersistedNotifier<bool>, bool>(
      (ref) => PersistedNotifier<bool>(
        SettingsStore.browserExtensionEnabled,
        (v) => SettingsStore.browserExtensionEnabled = v,
      ),
    );

/// Settings notifier combining all settings into one object for easy access
class SettingsNotifier extends StateNotifier<SettingsState> {
  SettingsNotifier(this._ref) : super(SettingsState.initial());

  final Ref _ref;

  Future<void> setBrowserExtensionEnabled(bool enabled) async {
    state = state.copyWith(isBrowserExtensionEnabled: enabled);
    _ref.read(browserExtensionEnabledProvider.notifier).state = enabled;
  }
}

/// Settings state combining all settings
class SettingsState {
  final bool? isBrowserExtensionEnabled;
  final int clipboardTimeout;
  final int autoLockTimeout;
  final bool flagSecureEnabled;
  final String themeMode;

  SettingsState({
    this.isBrowserExtensionEnabled,
    required this.clipboardTimeout,
    required this.autoLockTimeout,
    required this.flagSecureEnabled,
    required this.themeMode,
  });

  factory SettingsState.initial() {
    return SettingsState(
      isBrowserExtensionEnabled: SettingsStore.browserExtensionEnabled,
      clipboardTimeout: SettingsStore.clipboardTimeout,
      autoLockTimeout: SettingsStore.autoLockTimeout,
      flagSecureEnabled: SettingsStore.flagSecure,
      themeMode: SettingsStore.themeMode,
    );
  }

  SettingsState copyWith({
    bool? isBrowserExtensionEnabled,
    int? clipboardTimeout,
    int? autoLockTimeout,
    bool? flagSecureEnabled,
    String? themeMode,
  }) {
    return SettingsState(
      isBrowserExtensionEnabled:
          isBrowserExtensionEnabled ?? this.isBrowserExtensionEnabled,
      clipboardTimeout: clipboardTimeout ?? this.clipboardTimeout,
      autoLockTimeout: autoLockTimeout ?? this.autoLockTimeout,
      flagSecureEnabled: flagSecureEnabled ?? this.flagSecureEnabled,
      themeMode: themeMode ?? this.themeMode,
    );
  }
}

/// Combined settings provider
final settingsProvider = StateNotifierProvider<SettingsNotifier, SettingsState>(
  (ref) => SettingsNotifier(ref),
);
