import 'package:flutter/services.dart';

/// Thin wrapper around the native (Android) platform channels.
///
/// All calls are best-effort: on platforms or tests where the channel is not
/// registered they degrade silently so app functionality is never blocked.
class PlatformService {
  PlatformService._();

  static const MethodChannel _channel = MethodChannel(
    'com.nexxserve.nexxpass/platform',
  );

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
  static Future<void> writeSensitiveClipboard(String text, {int? timeoutMs}) async {
    try {
      await _channel.invokeMethod<void>('setSensitiveClip', {
        'text': text,
        'timeoutMs': ?timeoutMs,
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
}
