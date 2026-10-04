import 'package:flutter/services.dart';

/// Thin wrapper around the native (Android) platform channels.
///
/// All calls are best-effort: on platforms or tests where the channel is not
/// registered they degrade silently so app functionality is never blocked.
class PlatformService {
  PlatformService._();

  static const MethodChannel _channel =
      MethodChannel('com.nexxserve.nexxpass/platform');

  /// Enables or disables FLAG_SECURE on the window (blocks screenshots and
  /// app-switcher previews on Android).
  static Future<void> setSecureFlag(bool enabled) async {
    try {
      await _channel.invokeMethod<void>('setSecureFlag', {
        'enabled': enabled,
      });
    } on PlatformException {
      // Unsupported platform — ignore.
    } on MissingPluginException {
      // Channel not registered (tests/other platforms) — ignore.
    }
  }

  /// Writes [text] to the clipboard, requesting that it be treated as
  /// sensitive on Android 13+ (ClipDescription.EXTRA_IS_SENSITIVE).
  ///
  /// Falls back to the standard Flutter clipboard when the native channel is
  /// unavailable so the copy always succeeds.
  static Future<void> writeSensitiveClipboard(String text) async {
    try {
      await _channel.invokeMethod<void>('setSensitiveClip', {
        'text': text,
      });
      return;
    } on PlatformException {
      // Fall through to the standard clipboard.
    } on MissingPluginException {
      // Fall through to the standard clipboard.
    }
    await Clipboard.setData(ClipboardData(text: text));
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
}