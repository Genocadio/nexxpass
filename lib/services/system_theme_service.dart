import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

/// Service that interacts with native macOS platform channels to detect
/// and listen to system accent color updates.
class SystemThemeService {
  SystemThemeService._();

  static const MethodChannel _channel = MethodChannel(
    'com.nexxserve.nexxpass/macos_window',
  );
  static const MethodChannel _androidDeviceLockChannel = MethodChannel(
    'com.nexxserve.nexxpass/device_lock',
  );

  /// Fallback macOS system blue accent color (#007AFF).
  static const Color defaultMacOsAccentColor = Color(0xFF007AFF);

  /// Default monochrome accent color (#111114).
  static const Color defaultMonochromeAccentColor = Color(0xFF111114);

  /// Notifier for the live detected native macOS system accent color.
  static final ValueNotifier<Color?> macOsSystemAccentColor =
      ValueNotifier<Color?>(
        (!kIsWeb && Platform.isMacOS) ? defaultMacOsAccentColor : null,
      );

  /// Whether this macOS copy is signed by an Apple developer team. System
  /// AutoFill and the Keychain-backed Touch ID unlock need it
  /// (docs/macos-no-devlicense.md). False until the native side answers,
  /// so certificate-only settings stay hidden rather than flash in.
  static final ValueNotifier<bool> macTeamSigned = ValueNotifier<bool>(false);

  /// Whether this macOS copy is a Debug build, whose Touch ID unlock works
  /// without a team signature.
  static final ValueNotifier<bool> macDebugBuild = ValueNotifier<bool>(false);

  /// Live notifier for macOS "Open at Login" registration status.
  static final ValueNotifier<bool> launchAtLoginNotifier = ValueNotifier<bool>(
    true,
  );

  /// Live notifier for macOS "Keep Running in Background" (App Nap prevention) status.
  static final ValueNotifier<bool> keepInBackgroundNotifier =
      ValueNotifier<bool>(true);

  /// Live notifier for macOS Menu Bar Quick Access status item visibility.
  static final ValueNotifier<bool> menuBarEnabledNotifier = ValueNotifier<bool>(
    true,
  );

  /// Optional callback invoked when macOS reports that the screen locked or went to sleep.
  static VoidCallback? onScreenLocked;

  /// Optional callback invoked when the main macOS window is closed/hidden by the user (⌘W).
  static VoidCallback? onMainWindowClosed;

  /// Optional callback invoked when macOS wakes from system sleep.
  static VoidCallback? onSystemWake;

  /// Optional callback invoked when a native macOS Application Menu Bar or
  /// Status Bar Agent command is triggered (e.g. 'new_item', 'settings',
  /// 'lock_vault', 'search', 'toggle_sidebar', 'generator', 'import_data',
  /// 'export_data', 'about', 'view_all', 'view_monitor', 'refresh').
  static void Function(String command)? onMenuCommand;

  /// Fallback callback invoked for 'lock_vault' when no screen-level
  /// [onMenuCommand] handler is currently mounted.
  static VoidCallback? onLockVaultCommand;

  static bool _initialized = false;

  /// Dispatches a macOS menu bar command to the active listener.
  static void dispatchMenuCommand(String command) {
    if (onMenuCommand != null) {
      onMenuCommand!.call(command);
    } else if (command == 'lock_vault') {
      onLockVaultCommand?.call();
    }
  }

  /// Initializes the native channel listeners on macOS and Android.
  static void init() {
    if (_initialized || kIsWeb) return;
    if (Platform.isAndroid) {
      _initialized = true;
      _androidDeviceLockChannel.setMethodCallHandler((call) async {
        if (call.method == 'onDeviceLocked') {
          onScreenLocked?.call();
        }
      });
      return;
    }
    if (!Platform.isMacOS) return;
    _initialized = true;

    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onSystemAccentColorChanged') {
        final colorStr = call.arguments?['color'] as String?;
        if (colorStr != null) {
          final color = parseHexColor(colorStr);
          if (color != null) {
            macOsSystemAccentColor.value = color;
          }
        }
      } else if (call.method == 'onSystemScreenLocked') {
        onScreenLocked?.call();
      } else if (call.method == 'onMainWindowClosed') {
        onMainWindowClosed?.call();
      } else if (call.method == 'onSystemDidWake') {
        onSystemWake?.call();
      } else if (call.method == 'onLaunchAtLoginChanged') {
        final enabled = call.arguments?['enabled'] as bool?;
        if (enabled != null) {
          launchAtLoginNotifier.value = enabled;
        }
      } else if (call.method == 'onKeepInBackgroundChanged') {
        final enabled = call.arguments?['enabled'] as bool?;
        if (enabled != null) {
          keepInBackgroundNotifier.value = enabled;
        }
      } else if (call.method == 'onMenuBarEnabledChanged') {
        final enabled = call.arguments?['enabled'] as bool?;
        if (enabled != null) {
          menuBarEnabledNotifier.value = enabled;
        }
      } else if (call.method == 'onMacMenuCommand') {
        final command = call.arguments?['command'] as String?;
        if (command != null && command.isNotEmpty) {
          dispatchMenuCommand(command);
        }
      }
    });

    // Proactively query native macOS system accent color & startup/background state
    fetchSystemAccentColor();
    fetchSigningInfo();
    fetchLaunchAtLogin();
    fetchKeepInBackground();
    fetchMenuBarEnabled();
  }

  /// Proactively fetches the current macOS system accent color.
  static Future<Color?> fetchSystemAccentColor() async {
    if (kIsWeb || !Platform.isMacOS) return null;
    try {
      final colorStr = await _channel.invokeMethod<String>(
        'getSystemAccentColor',
      );
      if (colorStr != null) {
        final color = parseHexColor(colorStr);
        if (color != null) {
          macOsSystemAccentColor.value = color;
          return color;
        }
      }
    } catch (_) {
      // Degrades gracefully if channel is unavailable (e.g. tests)
    }
    return macOsSystemAccentColor.value;
  }

  /// Asks the native side how this copy is signed (see [macTeamSigned]).
  static Future<void> fetchSigningInfo() async {
    if (kIsWeb || !Platform.isMacOS) return;
    try {
      final info = await _channel.invokeMapMethod<String, Object?>(
        'getSigningInfo',
      );
      macTeamSigned.value = info?['teamSigned'] == true;
      macDebugBuild.value = info?['debug'] == true;
    } catch (_) {
      // No answer (tests, older native side): keep the features hidden.
    }
  }

  /// Queries whether NexxPass is registered to open at login on macOS.
  static Future<bool> fetchLaunchAtLogin() async {
    if (kIsWeb || !Platform.isMacOS) return launchAtLoginNotifier.value;
    try {
      final enabled = await _channel.invokeMethod<bool>('getLaunchAtLogin');
      if (enabled != null) {
        launchAtLoginNotifier.value = enabled;
        return enabled;
      }
    } catch (_) {}
    return launchAtLoginNotifier.value;
  }

  /// Enables or disables opening NexxPass at login on macOS via SMAppService / LaunchAgent.
  static Future<bool> setLaunchAtLogin(bool enabled) async {
    launchAtLoginNotifier.value = enabled;
    if (kIsWeb || !Platform.isMacOS) return true;
    try {
      final result = await _channel.invokeMethod<bool>(
        'setLaunchAtLogin',
        <String, dynamic>{'enabled': enabled},
      );
      return result ?? true;
    } catch (_) {
      return false;
    }
  }

  /// Queries whether NexxPass is configured to stay running in the background on macOS.
  static Future<bool> fetchKeepInBackground() async {
    if (kIsWeb || !Platform.isMacOS) return keepInBackgroundNotifier.value;
    try {
      final enabled = await _channel.invokeMethod<bool>('getKeepInBackground');
      if (enabled != null) {
        keepInBackgroundNotifier.value = enabled;
        return enabled;
      }
    } catch (_) {}
    return keepInBackgroundNotifier.value;
  }

  /// Enables or disables stable background execution (App Nap prevention & Menu Bar persistence).
  static Future<bool> setKeepInBackground(bool enabled) async {
    keepInBackgroundNotifier.value = enabled;
    if (kIsWeb || !Platform.isMacOS) return true;
    try {
      final result = await _channel.invokeMethod<bool>(
        'setKeepInBackground',
        <String, dynamic>{'enabled': enabled},
      );
      return result ?? true;
    } catch (_) {
      return false;
    }
  }

  /// Queries whether the NexxPass Menu Bar icon is enabled on macOS.
  static Future<bool> fetchMenuBarEnabled() async {
    if (kIsWeb || !Platform.isMacOS) return menuBarEnabledNotifier.value;
    try {
      final enabled = await _channel.invokeMethod<bool>('getMenuBarEnabled');
      if (enabled != null) {
        menuBarEnabledNotifier.value = enabled;
        return enabled;
      }
    } catch (_) {}
    return menuBarEnabledNotifier.value;
  }

  /// Enables or disables the NexxPass Menu Bar Quick Access icon on macOS.
  static Future<bool> setMenuBarEnabled(bool enabled) async {
    menuBarEnabledNotifier.value = enabled;
    if (kIsWeb || !Platform.isMacOS) return true;
    try {
      final result = await _channel.invokeMethod<bool>(
        'setMenuBarEnabled',
        <String, dynamic>{'enabled': enabled},
      );
      return result ?? true;
    } catch (_) {
      return false;
    }
  }

  /// Opens macOS System Settings -> General -> Login Items & Extensions.
  static Future<void> openLoginItemsSettings() async {
    if (kIsWeb || !Platform.isMacOS) return;
    try {
      await _channel.invokeMethod<bool>('openLoginItemsSettings');
    } catch (_) {}
  }

  /// Parses a hex string (`#AARRGGBB`, `#RRGGBB`, or without `#`) into [Color].
  static Color? parseHexColor(String hex) {
    var str = hex.replaceAll('#', '').trim();
    if (str.length == 6) {
      str = 'FF$str';
    }
    if (str.length != 8) return null;
    final val = int.tryParse(str, radix: 16);
    if (val != null) {
      return Color(val);
    }
    return null;
  }
}
