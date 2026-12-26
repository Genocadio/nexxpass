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
///
/// **Background behaviour.** Android 10+ only lets the foreground app (or the
/// default IME) read *and* write the clipboard, and a backgrounded Dart timer
/// may not run while the process is frozen. The auto-clear timer is therefore
/// deliberately **not** cancelled when the app leaves the foreground — that
/// keeps the value pasteable into other apps for the configured window — and
/// [clearIfExpired] is called on resume, where the app may touch the clipboard
/// again, to finish a clear whose deadline passed while away. Locking the vault
/// makes the value stale immediately, so that path calls [clearNow].
class ClipboardService {
  ClipboardService._();
  static ClipboardService? _instance;
  static ClipboardService get instance => _instance ??= ClipboardService._();

  Timer? _clearTimer;
  String? _lastCopiedValue;

  /// Wall-clock deadline of the pending clear. Tracked separately from the
  /// timer because a frozen process does not run the timer: on resume the
  /// deadline is what tells us the clear is already due.
  DateTime? _clearAt;

  /// Copies [value] to the clipboard (marked sensitive where supported) and
  /// starts a clear timer. When it fires, the clipboard is cleared only if it
  /// still holds the value this call wrote.
  ///
  /// [clearAfter] defaults to the user's **Clipboard auto-clear** setting
  /// (Settings → Security, default 30 s), so every copy honours it unless a
  /// caller deliberately overrides the duration. Clamped to a 10 s minimum.
  ///
  /// Returns the actual timeout duration used.
  Duration copyWithAutoClear(String value, {Duration? clearAfter}) {
    final requested =
        clearAfter ?? Duration(seconds: SettingsStore.clipboardTimeout);
    final clampedTimeout = requested < const Duration(seconds: 10)
        ? const Duration(seconds: 10)
        : requested;

    // Cancel any pending clear from a previous copy.
    _clearTimer?.cancel();

    _lastCopiedValue = value;
    _clearAt = DateTime.now().add(clampedTimeout);
    unawaited(
      PlatformService.writeSensitiveClipboard(
        value,
        timeoutMs: clampedTimeout.inMilliseconds,
        localOnly: SettingsStore.localOnlyClipboard,
      ),
    );

    _clearTimer = Timer(clampedTimeout, () => _clearIfStillOurs(value));

    return clampedTimeout;
  }

  /// Cancels any pending clipboard clear and forgets the copied value.
  void cancelPendingClear() {
    _clearTimer?.cancel();
    _clearTimer = null;
    _clearAt = null;
    _lastCopiedValue = null;
  }

  /// Immediately clears the clipboard if it still holds the last copied value.
  ///
  /// Cancels any pending auto-clear timer so it cannot fire later. Used on
  /// lock, where a copied password must not outlive the open session.
  Future<void> clearNow() async {
    _clearTimer?.cancel();
    _clearTimer = null;
    final value = _lastCopiedValue;
    if (value != null) {
      await _clearIfStillOurs(value);
    }
  }

  /// Finishes a clear whose deadline passed while the app was in the
  /// background. Call on resume: the app is foreground again, so the clipboard
  /// read and write that a background app is not allowed to perform succeed
  /// here. A no-op while a clear is still pending or not yet due.
  Future<void> clearIfExpired() async {
    if (_lastCopiedValue == null) return;
    // Either the timer already fired (and could not read the clipboard from the
    // background, so it left the value in place) or it never ran because the
    // process was frozen — `_clearTimer == null` covers the first, the deadline
    // the second. Anything not yet due is left to the timer.
    final at = _clearAt;
    if (_clearTimer != null && (at == null || DateTime.now().isBefore(at))) {
      return;
    }
    await clearNow();
  }

  Future<void> _clearIfStillOurs(String expectedValue) async {
    try {
      final current = await Clipboard.getData(Clipboard.kTextPlain);
      if (current == null) {
        // Could not read the clipboard — on Android 10+ a backgrounded app
        // gets null. Leave the value and deadline in place so a foreground
        // clearIfExpired can finish the job; this timer is done either way.
        _clearTimer = null;
        return;
      }
      if (current.text == expectedValue) {
        await PlatformService.clearSensitiveClipboard();
      }
      // Resolved (wiped, or it now holds someone else's value): forget it.
      _clearTimer = null;
      _lastCopiedValue = null;
      _clearAt = null;
    } catch (_) {
      // Permission denied / transient failure: keep the deadline so a later
      // foreground attempt can retry.
      _clearTimer = null;
    }
  }
}
