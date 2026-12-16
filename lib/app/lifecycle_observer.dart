import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/constants/settings_store.dart';
import '../features/settings/providers/settings_provider.dart';
import 'auto_lock_guard.dart';
import 'vault_lock.dart';
import '../services/clipboard_service.dart';
import '../services/system_theme_service.dart';
import '../services/vault_service.dart';
import '../features/autofill/autofill_platform_service.dart';

/// Monitors app lifecycle and user activity, and locks the vault when — and
/// only when — one of these happens:
///
///  * **The app goes to the background.** With a timeout of `0` the lock is
///    immediate; with `N > 0` after N seconds in the background; never with
///    `Never (-1)`.
///  * **N seconds pass in the foreground without any interaction.**
///
/// Opening or returning to the app is never itself a reason to lock: every
/// resume grants a full, fresh inactivity window. While a pointer is down
/// (tap, scroll, long press) the timer will not lock — an expiry mid-touch
/// re-arms instead, and lifting the pointer restarts the window. The same
/// goes while a screen holds unsaved edits (see [unsavedEditsQuery]), and
/// text input counts as interaction through [noteUserInteraction] because the
/// soft keyboard lives in a window of its own.
///
/// The background window is a timer, not a wall-clock comparison, so it also
/// survives a suspended process: an expired Dart timer fires as soon as the
/// event loop runs again on resume. As a belt-and-braces for the race where
/// the resumed lifecycle event is processed *before* that overdue timer,
/// resume also compares the wall-clock background time against the timeout
/// and locks if the window was already due. Either way the rule is the same:
/// a lock that lands at open was earned by time spent in the background, not
/// by the act of opening.
///
/// Respects [autoLockTimeoutProvider] (seconds):
///   - 0: Lock immediately when app goes to background.
///   - >0: Lock after the configured duration in background / inactivity.
///   - -2 ([SettingsStore.autoLockOnDeviceLock]): Stay unlocked until the
///     device/screen locks.
///   - -1: Never lock automatically.
class AppLifecycleObserver with WidgetsBindingObserver {
  final WidgetRef ref;

  /// Foreground inactivity window; null when no window is running (timeout
  /// disabled, or the vault is locked).
  Timer? _inactivityTimer;

  /// Background window; only armed while the app is in the background.
  Timer? _bgTimer;

  /// When the app entered the background — set on the *first* background
  /// event and cleared on resume. `hidden` is reported again on the way back
  /// up (paused → hidden → inactive → resumed), so it must not be allowed to
  /// re-stamp this and hide a long absence.
  DateTime? _pausedAt;

  bool _locking = false;

  /// Set once [dispose] has run: timers and in-flight lock attempts that
  /// resolve afterwards must not touch a torn-down provider container.
  bool _disposed = false;

  /// How long to wait before retrying a lock that was suppressed by an active
  /// autofill unlock session — short enough that the vault does not stay open
  /// for long, long enough not to spin on the channel.
  static const _lockRetry = Duration(seconds: 5);

  /// Pointers currently held down. Auto-lock is suppressed while the user is
  /// physically touching the screen, whatever the clock says.
  int _activePointers = 0;

  /// How many consecutive times auto-lock has been re-armed by an unsaved
  /// editor. Capped at [_maxDirtyEditorRearms] so an abandoned dirty form does
  /// not suppress auto-lock indefinitely.
  int _dirtyEditorRearmCount = 0;
  static const int _maxDirtyEditorRearms = 5;

  AppLifecycleObserver(this.ref) {
    WidgetsBinding.instance.addObserver(this);
    // Text input has no pointer event in this process (the IME is its own
    // window), so screens report keystrokes through this hook instead.
    noteUserInteraction = noteInteraction;
    // On macOS, lock the vault when the system screen locks or enters sleep.
    SystemThemeService.onScreenLocked = _onSystemScreenLocked;
    SystemThemeService.onMainWindowClosed = _onMainWindowClosed;
    // A fresh window from app start: opening never locks by itself.
    resetInactivityTimer();
  }

  void _onSystemScreenLocked() {
    if (_disposed) return;
    final timeoutSec = ref.read(autoLockTimeoutProvider);
    // Explicit "Until device locks" mode always locks when the device locks.
    if (timeoutSec == SettingsStore.autoLockOnDeviceLock) {
      unawaited(_lock());
      return;
    }
    if (!ref.read(lockOnScreenLockProvider)) return;
    // Respect "Never (-1)" only if the user explicitly disabled auto-lock.
    if (timeoutSec < 0) return;
    unawaited(_lock());
  }

  void _onMainWindowClosed() {
    if (_disposed) return;
    if (!ref.read(lockOnWindowCloseProvider)) return;
    unawaited(_lock());
  }

  void dispose() {
    _disposed = true;
    // Take the hook back rather than leave it pointing at a dead observer
    // (the closure keeps `ref`, and with it the whole app element, alive).
    // `==`, not `identical`: Dart does not canonicalise instance-method
    // tear-offs — `identical(a.go, a.go)` is false — but `==` is true for the
    // same method on the same receiver and false for anyone else's, which is
    // exactly the "is this still mine to clear?" test.
    if (noteUserInteraction == noteInteraction) {
      noteUserInteraction = null;
    }
    if (SystemThemeService.onScreenLocked == _onSystemScreenLocked) {
      SystemThemeService.onScreenLocked = null;
    }
    if (SystemThemeService.onMainWindowClosed == _onMainWindowClosed) {
      SystemThemeService.onMainWindowClosed = null;
    }
    WidgetsBinding.instance.removeObserver(this);
    _inactivityTimer?.cancel();
    _bgTimer?.cancel();
  }

  /// A pointer went down anywhere in the app.
  void notePointerDown() {
    _activePointers++;
    resetInactivityTimer();
  }

  /// A pointer lifted or was cancelled.
  void notePointerUp() {
    if (_activePointers > 0) _activePointers--;
    resetInactivityTimer();
  }

  /// Any other user activity (pointer move / hover / signal): restart the
  /// foreground inactivity window.
  void noteInteraction() => resetInactivityTimer();

  /// Restarts the foreground inactivity window with a full timeout.
  ///
  /// A no-op after [dispose]: the interaction hook registered in the
  /// constructor outlives the observer, so a screen reporting a keystroke
  /// during teardown must not re-arm a timer nobody will ever cancel.
  void resetInactivityTimer() {
    if (_disposed) return;
    _dirtyEditorRearmCount = 0;
    _armInactivityTimerOnly();
  }

  /// Clears any pending background-lock state when the vault is unlocked from
  /// outside the main window (e.g., macOS Menu Bar or browser extension).
  void noteExternalUnlock() {
    if (_disposed) return;
    _pausedAt = null;
    _bgTimer?.cancel();
    _bgTimer = null;
    _activePointers = 0;
    resetInactivityTimer();
  }

  void _armInactivityTimerOnly() {
    if (_disposed) return;
    _inactivityTimer?.cancel();
    final timeoutSec = ref.read(autoLockTimeoutProvider);
    // 0 means "background only" (no foreground countdown at all), <0 means
    // never — neither gets a foreground timer.
    if (timeoutSec <= 0) return;
    _inactivityTimer = Timer(Duration(seconds: timeoutSec), _onInactivity);
  }

  void _onInactivity() {
    if (_activePointers > 0) {
      // The window expired mid-touch: the user IS interacting, so never
      // lock. Re-arm; releasing the pointer restarts the window anyway.
      resetInactivityTimer();
      return;
    }
    if (unsavedEditsQuery?.call() ?? false) {
      // Same reasoning for an editor mid-edit: the redirect this lock
      // performs would dispose the form and silently drop the user's work.
      // Re-arming keeps the window honest — capped at 5 consecutive re-arms
      // so an abandoned dirty form does not suppress auto-lock indefinitely.
      if (_dirtyEditorRearmCount < _maxDirtyEditorRearms) {
        _dirtyEditorRearmCount++;
        _armInactivityTimerOnly();
        return;
      }
      _dirtyEditorRearmCount = 0;
    }
    // No-op (and no re-arm) when already locked: the next unlock happens
    // through a tap, which arms a fresh window.
    unawaited(
      _lock().then((suppressed) {
        // An autofill unlock session is holding the vault open: retry shortly
        // instead of dropping the attempt, which used to disable auto-lock
        // until the next background episode.
        if (suppressed && !_disposed) _armInactivityRetry();
      }),
    );
  }

  /// Re-arms the inactivity window shortly, respecting a disabled timeout.
  void _armInactivityRetry() {
    if (ref.read(autoLockTimeoutProvider) <= 0) return;
    _inactivityTimer?.cancel();
    _inactivityTimer = Timer(_lockRetry, _onInactivity);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Only treat the app as backgrounded when it is actually placed in the
    // background (paused/hidden). Inactive state occurs during transient
    // system overlays (BiometricPrompt, autofill sheets, keyboard) and must
    // NOT lock or clear anything.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      // `hidden` is reported once on the way down and again on the way back
      // up; only the first event of a background episode starts it.
      if (_pausedAt != null) return;
      _pausedAt = DateTime.now();
      _activePointers = 0;
      _inactivityTimer?.cancel();
      // The clipboard's own clear timer keeps running: Android 10+ makes a
      // background app unable to read or write the clipboard, so wiping here
      // would either no-op (and then never happen, because the timer was
      // cancelled) or delete the value the user is about to paste into another
      // app. The overdue clear is finished on resume via clearIfExpired().
      final timeoutSec = ref.read(autoLockTimeoutProvider);
      if (timeoutSec == 0) {
        _onBackgroundTimeout();
      } else if (timeoutSec > 0) {
        _bgTimer?.cancel();
        _bgTimer = Timer(Duration(seconds: timeoutSec), _onBackgroundTimeout);
      }
    } else if (state == AppLifecycleState.resumed) {
      final paused = _pausedAt;
      _pausedAt = null;
      final bg = _bgTimer;
      _bgTimer = null;
      final timeoutSec = ref.read(autoLockTimeoutProvider);
      if (bg != null && timeoutSec >= 0) {
        final overdue =
            !bg.isActive ||
            (paused != null &&
                DateTime.now().difference(paused) >=
                    Duration(seconds: timeoutSec));
        if (overdue) {
          // The background window ran out (the timer fired while the app
          // was suspended, or wall-clock time says the absence was longer
          // than the timeout): the lock was due in the background.
          unawaited(_lock());
        } else {
          bg.cancel();
        }
      }
      // Coming back always starts a fresh, full inactivity window — opening
      // the app never shortens the time the user gets to interact.
      _activePointers = 0;
      resetInactivityTimer();
      // The clipboard timer may not have run while the process was frozen, and
      // a background app cannot clear the clipboard; now that we are foreground
      // again, finish an overdue clear.
      unawaited(ClipboardService.instance.clearIfExpired());
    }
  }

  /// The background window ran out: lock now, or — if an autofill unlock
  /// session is holding the vault open, or a multi-step autofill flow is
  /// still live — retry shortly while still backgrounded, instead of
  /// dropping the attempt for good.
  void _onBackgroundTimeout() {
    unawaited(() async {
      final suppressed = await _lock();
      if (_disposed) return;
      if (suppressed && _pausedAt != null) {
        _bgTimer = Timer(_lockRetry, _onBackgroundTimeout);
      }
    }());
  }

  /// Returns `true` when the lock was **suppressed** by an active autofill
  /// unlock session or a live autofill flow elsewhere: the caller must
  /// re-arm its timer so the lock eventually lands. Suppression used to be a
  /// plain `return`, which silently disabled auto-lock for the rest of that
  /// background episode.
  Future<bool> _lock() async {
    if (!VaultService.instance.isUnlocked() || _locking) return false;
    if (_disposed) return false;

    // An unlock activity in the foreground, or a fill flow in another app
    // within its native flow window, both mean this vault is mid-use.
    try {
      final defer = await AutofillPlatformService.instance
          .shouldSuppressAutoLock();
      if (defer) {
        debugPrint(
          'AppLifecycleObserver: Suppressing lock — autofill session or flow active',
        );
        return true;
      }
    } catch (_) {}

    if (_disposed) return false;
    _locking = true;
    await closeVaultSession();
    // Same cleanup the manual lock button uses, shared so the two paths can
    // never drift apart.
    if (!_disposed) finishVaultLock(ref.read);
    _locking = false;
    return false;
  }
}
