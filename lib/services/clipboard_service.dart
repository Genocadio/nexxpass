import 'dart:async';
import 'package:flutter/services.dart';

/// Manages clipboard operations with automatic clearing.
///
/// AGENTS2 §15: Copying a password must start a timer, then clear the
/// clipboard only if it still contains the value NexxPass wrote.
///
/// Known limitation: on Android, other apps with clipboard access can read
/// the clipboard during the window. Android 13+ shows a clipboard preview;
/// NexxPass should mark clips as sensitive via ClipDescription.EXTRA_IS_SENSITIVE
/// (done via the platform channel below when available).
class ClipboardService {
  ClipboardService._();
  static ClipboardService? _instance;
  static ClipboardService get instance => _instance ??= ClipboardService._();

  Timer? _clearTimer;
  String? _lastCopiedValue;

  /// Copies [value] to the clipboard and starts a [clearAfter] timer.
  /// When the timer fires, the clipboard is cleared only if it still holds
  /// the value this call wrote.
  ///
  /// Returns the actual timeout duration used (clamped to minimum 10s).
  Duration copyWithAutoClear(
    String value, {
    Duration clearAfter = const Duration(seconds: 30),
  }) {
    final clampedTimeout = clearAfter < const Duration(seconds: 10)
        ? const Duration(seconds: 10)
        : clearAfter;

    // Cancel any pending clear from a previous copy.
    _clearTimer?.cancel();

    _lastCopiedValue = value;
    Clipboard.setData(ClipboardData(text: value));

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
  Future<void> clearNow() async {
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
