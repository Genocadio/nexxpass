import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

/// Thin wrapper around the native (Android) platform channels.
///
/// All calls are best-effort: on platforms or tests where the channel is not
/// registered they degrade silently so app functionality is never blocked.
class PlatformService {
  PlatformService._();

  static const MethodChannel _channel = MethodChannel(
    'com.nexxserve.nexxpass/platform',
  );

  static Future<Map<String, dynamic>> Function(Map<String, dynamic> request)?
  _browserExtensionHandler;
  static Future<Map<String, dynamic>> Function(Map<String, dynamic> args)?
  _menuBarUnlockHandler;
  static void Function(String? browserKey)?
  _revokeBrowserExtensionSessionHandler;

  static void _ensureMethodCallHandler() {
    if (_browserExtensionHandler == null &&
        _menuBarUnlockHandler == null &&
        _revokeBrowserExtensionSessionHandler == null) {
      _channel.setMethodCallHandler(null);
      return;
    }
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onBrowserExtensionRequest' &&
          _browserExtensionHandler != null) {
        final args =
            (call.arguments as Map?)?.cast<String, dynamic>() ??
            const <String, dynamic>{};
        return _browserExtensionHandler!(args);
      }
      if (call.method == 'onMenuBarUnlockRequest' &&
          _menuBarUnlockHandler != null) {
        final args =
            (call.arguments as Map?)?.cast<String, dynamic>() ??
            const <String, dynamic>{};
        return _menuBarUnlockHandler!(args);
      }
      if (call.method == 'revokeBrowserExtensionSession' &&
          _revokeBrowserExtensionSessionHandler != null) {
        final browserKey = call.arguments as String?;
        _revokeBrowserExtensionSessionHandler!(browserKey);
        return true;
      }
      return null;
    });
  }

  /// Registers a Dart handler for incoming `onBrowserExtensionRequest` calls
  /// forwarded from `BrowserExtensionManager` on macOS.
  static void setBrowserExtensionRequestHandler(
    Future<Map<String, dynamic>> Function(Map<String, dynamic> request)?
    handler,
  ) {
    _browserExtensionHandler = handler;
    _ensureMethodCallHandler();
  }

  /// Registers a Dart handler for incoming `onMenuBarUnlockRequest` calls
  /// from the macOS Menu Bar popover.
  static void setMenuBarUnlockHandler(
    Future<Map<String, dynamic>> Function(Map<String, dynamic> args)? handler,
  ) {
    _menuBarUnlockHandler = handler;
    _ensureMethodCallHandler();
  }

  /// Registers a Dart handler for `revokeBrowserExtensionSession` calls
  /// from `BrowserExtensionManager` on macOS.
  static void setRevokeBrowserExtensionSessionHandler(
    void Function(String? browserKey)? handler,
  ) {
    _revokeBrowserExtensionSessionHandler = handler;
    _ensureMethodCallHandler();
  }

  /// Notifies the macOS Menu Bar agent whether the vault is currently unlocked.
  static Future<void> setVaultUnlocked(bool unlocked) async {
    if (kIsWeb || !Platform.isMacOS) return;

    try {
      await _channel.invokeMethod<void>('setVaultUnlocked', {
        'unlocked': unlocked,
      });
    } on PlatformException {
      // Unsupported — ignore.
    } on MissingPluginException {
      // Channel not registered — ignore.
    }
  }

  /// Notifies the macOS Menu Bar agent whether a vault has been created/linked yet.
  static Future<void> setVaultExists(bool exists) async {
    if (kIsWeb || !Platform.isMacOS) return;

    try {
      await _channel.invokeMethod<void>('setVaultExists', {'exists': exists});
    } on PlatformException {
      // Unsupported — ignore.
    } on MissingPluginException {
      // Channel not registered — ignore.
    }
  }

  /// Drops down the macOS Menu Bar popover focused on password entry,
  /// or activates the main window if no Menu Bar status item is enabled.
  static Future<String?> showUnlockPrompt() async {
    if (kIsWeb || !Platform.isMacOS) return null;

    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'showUnlockPrompt',
      );
      return result?['mode'] as String?;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Enables or disables FLAG_SECURE on the window (blocks screenshots and
  /// app-switcher previews on Android).
  static Future<void> setSecureFlag(bool enabled) async {
    try {
      await _channel.invokeMethod<void>('setSecureFlag', {'enabled': enabled});
    } on PlatformException {
      // Unsupported platform — ignore.
    } on MissingPluginException {
      // Channel not registered (tests/other platforms) — ignore.
    }
  }

  /// Writes [text] to the clipboard, requesting that it be treated as
  /// sensitive on Android 13+ (ClipDescription.EXTRA_IS_SENSITIVE) and
  /// Samsung One UI.
  ///
  /// Falls back to the standard Flutter clipboard when the native channel is
  /// unavailable so the copy always succeeds.
  static Future<void> writeSensitiveClipboard(
    String text, {
    int? timeoutMs,
    bool? localOnly,
  }) async {
    try {
      await _channel.invokeMethod<void>('setSensitiveClip', {
        'text': text,
        'timeoutMs': ?timeoutMs,
        'localOnly': ?localOnly,
      });
      return;
    } on PlatformException {
      // Fall through to the standard clipboard.
    } on MissingPluginException {
      // Fall through to the standard clipboard.
    }
    await Clipboard.setData(ClipboardData(text: text));
  }

  /// Clears the clipboard natively on Android using [ClipboardManager.clearPrimaryClip]
  /// (API 28+).
  ///
  /// This avoids leaving an empty-string clip on Samsung One UI clipboard history
  /// or triggering a blank preview overlay on Google Pixel (Android 13+).
  /// Falls back to writing an empty string via the standard Flutter clipboard when
  /// the native channel is unavailable.
  static Future<void> clearSensitiveClipboard() async {
    try {
      await _channel.invokeMethod<void>('clearSensitiveClip');
      return;
    } on PlatformException {
      // Fall through to the standard clipboard.
    } on MissingPluginException {
      // Fall through to the standard clipboard.
    }
    await Clipboard.setData(const ClipboardData(text: ''));
  }

  /// Writes decrypted attachment [bytes] into the device's Downloads
  /// collection, returning a human-readable location (or null when the export
  /// was refused or unsupported).
  static Future<String?> exportAttachment({
    required Uint8List bytes,
    required String filename,
    required String mime,
  }) async {
    try {
      return await _channel.invokeMethod<String>('saveToDownloads', {
        'bytes': bytes,
        'filename': filename,
        'mime': mime,
      });
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Runs an Android credential transfer (CXP/CXF) *into* NexxPass: the
  /// system selector offers every installed provider that registered an
  /// export, and the chosen one hands back a FIDO Credential Exchange
  /// Format document for the import pipeline.
  ///
  /// Returns null when the user cancels the selector or no provider offers
  /// an export; a genuine failure throws [PlatformException] with a
  /// user-readable message.
  static Future<String?> importFromProvider() async {
    try {
      return await _channel.invokeMethod<String>('importFromProvider');
    } on MissingPluginException {
      return null;
    }
  }

  /// Registers NexxPass with the system as a credential-transfer *export*
  /// source (the `registerExport()` role of the Credentials Transfer API),
  /// so other password managers can pull credentials out of NexxPass. The
  /// export itself stays gated behind unlock + confirmation; see
  /// `CredentialExportActivity`. Idempotent and best-effort — a system
  /// refusal leaves the transfer entry absent without breaking anything.
  static Future<void> registerCredentialExport() async {
    try {
      await _channel.invokeMethod<void>('registerCredentialExport');
    } on PlatformException {
      // Unsupported OS tier or system refusal — ignore.
    } on MissingPluginException {
      // Channel not registered (tests/other platforms) — ignore.
    }
  }

  // Browser Extension Methods (macOS)

  /// Check if the native messaging host is installed and accessible (macOS only)
  static Future<bool> checkNativeMessagingHostStatus() async {
    if (!Platform.isMacOS) return false;

    try {
      final result = await _channel.invokeMethod<bool>(
        'checkNativeMessagingHost',
      );
      return result ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Register native messaging host manifests for supported browsers (macOS only)
  static Future<bool> registerNativeHost() async {
    if (!Platform.isMacOS) return false;

    try {
      final result = await _channel.invokeMethod<bool>('registerNativeHost');
      return result ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Returns a shell command to install the native host manifests outside App Sandbox (macOS only)
  static Future<String?> getManifestInstallCommand() async {
    if (!Platform.isMacOS) return null;

    try {
      return await _channel.invokeMethod<String>('getManifestInstallCommand');
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Get configured browser extension IDs and native host paths (macOS only)
  static Future<Map<String, dynamic>> getExtensionConfig() async {
    if (!Platform.isMacOS) return {};

    try {
      final result = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'getExtensionConfig',
      );
      return result?.cast<String, dynamic>() ?? {};
    } on PlatformException {
      return {};
    } on MissingPluginException {
      return {};
    }
  }

  /// Save extension ID for a browser ('chrome', 'edge', or 'firefox') and re-register manifests
  static Future<Map<String, dynamic>> setExtensionId(
    String browser,
    String extensionId,
  ) async {
    if (!Platform.isMacOS) return {};

    try {
      final result = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'setExtensionId',
        {'browser': browser, 'extensionId': extensionId},
      );
      return result?.cast<String, dynamic>() ?? {};
    } on PlatformException {
      return {};
    } on MissingPluginException {
      return {};
    }
  }

  /// Get list of connected browsers (macOS only)
  static Future<List<Map<String, dynamic>>> getConnectedBrowsers() async {
    if (!Platform.isMacOS) return [];

    try {
      final result = await _channel.invokeMethod<List<dynamic>>(
        'getConnectedBrowsers',
      );
      return (result ?? [])
          .whereType<Map<Object?, Object?>>()
          .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
          .toList();
    } on PlatformException {
      return [];
    } on MissingPluginException {
      return [];
    }
  }

  /// Enable or disable browser extension support (macOS only)
  static Future<void> setBrowserExtensionEnabled(bool enabled) async {
    if (!Platform.isMacOS) return;

    try {
      await _channel.invokeMethod<void>('setBrowserExtensionEnabled', {
        'enabled': enabled,
      });
    } on PlatformException {
      // Unsupported — ignore
    } on MissingPluginException {
      // Channel not registered — ignore
    }
  }

  /// Check if all browsers are allowed or only registered/allowed browsers
  static Future<bool> getAllowAllBrowsers() async {
    if (!Platform.isMacOS) return false;

    try {
      final result = await _channel.invokeMethod<bool>('getAllowAllBrowsers');
      return result ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Set whether all browsers are allowed or only explicitly allowed ones
  static Future<void> setAllowAllBrowsers(bool allowAll) async {
    if (!Platform.isMacOS) return;

    try {
      await _channel.invokeMethod<void>('setAllowAllBrowsers', {
        'allowAll': allowAll,
      });
    } on PlatformException {
      // Unsupported — ignore
    } on MissingPluginException {
      // Channel not registered — ignore
    }
  }

  /// Allow or block a specific browser ('chrome', 'firefox', 'edge', 'safari')
  static Future<void> setBrowserAllowed(String browser, bool allowed) async {
    if (!Platform.isMacOS) return;

    try {
      await _channel.invokeMethod<void>('setBrowserAllowed', {
        'browser': browser,
        'allowed': allowed,
      });
    } on PlatformException {
      // Unsupported — ignore
    } on MissingPluginException {
      // Channel not registered — ignore
    }
  }

  /// Revoke access for a specific browser extension
  static Future<void> revokeBrowserAccess(
    String extensionId, {
    String? browser,
  }) async {
    if (!Platform.isMacOS) return;

    try {
      await _channel.invokeMethod<void>('revokeBrowserAccess', {
        'extensionId': extensionId,
        'browser': ?browser,
      });
    } on PlatformException {
      rethrow;
    } on MissingPluginException {
      // Channel not registered — ignore
    }
  }

  /// Open a URL in the default browser
  static Future<void> openURL(String url) async {
    try {
      final uri = Uri.parse(url);
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri);
      }
    } catch (e) {
      // Ignore URL launch errors
    }
  }

  /// Quits the macOS application and its Menu Bar background helper.
  static Future<void> quitApp() async {
    if (kIsWeb || !Platform.isMacOS) return;
    try {
      await _channel.invokeMethod<void>('quitApp');
    } on PlatformException {
      // Ignore
    } on MissingPluginException {
      // Ignore
    }
  }

  /// Shows a vault notice as a macOS notification, replacing an earlier one
  /// with the same [id]. False when notifications are off or unavailable.
  static Future<bool> postSystemNotice({
    required String id,
    required String title,
    String body = '',
  }) async {
    if (kIsWeb || !Platform.isMacOS) return false;
    try {
      return await _channel.invokeMethod<bool>('postNotice', {
            'id': id,
            'title': title,
            'body': body,
          }) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Takes a notice's macOS notification away once the notice is resolved.
  static Future<void> clearSystemNotice(String id) async {
    if (kIsWeb || !Platform.isMacOS) return;
    try {
      await _channel.invokeMethod<bool>('clearNotice', {'id': id});
    } on PlatformException {
      // Ignore
    } on MissingPluginException {
      // Ignore
    }
  }

  /// Cleans up all macOS system integrations (Login Item, LaunchAgent plist,
  /// Browser Native Messaging manifests, AutoFill credential identities, and
  /// Keychain entries) and optionally deletes local vault data and moves
  /// NexxPass.app to the Trash before quitting.
  static Future<void> performUninstallCleanup({
    required bool deleteVaultData,
    bool moveAppToTrash = false,
    bool quitAfter = true,
  }) async {
    // The Mac interface offers this (the host OS in the app; settable in tests).
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) return;

    try {
      await _channel.invokeMethod<void>('performUninstallCleanup', {
        'deleteVaultData': deleteVaultData,
        'moveAppToTrash': moveAppToTrash,
        'quitAfter': quitAfter,
      });
    } on PlatformException {
      // Ignore
    } on MissingPluginException {
      // Ignore
    }
  }
}
