import 'dart:async';
import 'package:flutter/services.dart';
import '../core/constants/settings_store.dart';
import 'platform_service.dart';

/// Manages clipboard operations with automatic clearing.
///
/// AGENTS2 §15: Copying a password must start a timer, then clear the
/// clipboard only if it still contains the value NexxPass wrote.
///
/// On Android, clips are marked sensitive via
/// ClipDescription.EXTRA_IS_SENSITIVE (Android 13+) to suppress the clipboard
/// preview and hide the value from insensitive consumers.
class ClipboardService {
  ClipboardService._();
  static ClipboardService? _instance;
  static ClipboardService get instance => _instance ??= ClipboardService._();

  Timer? _clearTimer;
  String? _lastCopiedValue;

  /// Copies [value] to the clipboard (marked sensitive where supported) and
  /// starts a clear timer. When it fires, the clipboard is cleared only if it
  /// still holds the value this call wrote.
  ///
  /// [clearAfter] defaults to the user's **Clipboard auto-clear** setting
  /// (Settings → Security, default 30 s), so every copy honours it unless a
  /// caller deliberately overrides the duration. Clamped to a 10 s minimum.
  ///
  /// Returns the actual timeout duration used.
  Duration copyWithAutoClear(
    String value, {
    Duration? clearAfter,
  }) {
    final requested =
        clearAfter ?? Duration(seconds: SettingsStore.clipboardTimeout);
    final clampedTimeout = requested < const Duration(seconds: 10)
        ? const Duration(seconds: 10)
        : requested;

    // Cancel any pending clear from a previous copy.
    _clearTimer?.cancel();

    _lastCopiedValue = value;
    unawaited(PlatformService.writeSensitiveClipboard(value));

    _clearTimer = Timer(clampedTimeout, () async {
      await _clearIfStillOurs(value);
    });

    return clampedTimeout;
  }

  /// Cancels any pending clipboard clear timer.
  void cancelPendingClear() {
    _clearTimer?.cancel();
    _clearTimer = null;
  }

  /// Immediately clears the clipboard if it still holds the last copied value.
  ///
  /// Cancels any pending auto-clear timer so it cannot fire later.
  Future<void> clearNow() async {
    // Cancel first: _clearIfStillOurs nulls _clearTimer, losing the reference.
    _clearTimer?.cancel();
    _clearTimer = null;
    if (_lastCopiedValue != null) {
      await _clearIfStillOurs(_lastCopiedValue!);
    }
  }

  Future<void> _clearIfStillOurs(String expectedValue) async {
    try {
      final current = await Clipboard.getData(Clipboard.kTextPlain);
      if (current?.text == expectedValue) {
        await Clipboard.setData(const ClipboardData(text: ''));
      }
    } catch (_) {
      // If we can't read the clipboard (permission denied on some Android
      // versions), silently skip — we already did our best.
    } finally {
      _lastCopiedValue = null;
      _clearTimer = null;
    }
  }
}
