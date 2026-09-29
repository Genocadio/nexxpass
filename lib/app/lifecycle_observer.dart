import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../app/router.dart';
import '../features/authentication/providers/auth_provider.dart';
import '../features/settings/providers/settings_provider.dart';
import '../features/vault/providers/vault_provider.dart';
import '../services/clipboard_service.dart';
import '../services/vault_service.dart';
import '../features/autofill/autofill_platform_service.dart';

/// Monitors app lifecycle and locks vault on background / inactivity timeout.
///
/// Respects [autoLockTimeoutProvider] (seconds):
///   - 0: Lock immediately when app goes to background.
///   - >0: Lock after the configured duration in background / inactivity.
///   - <0: Never lock automatically.
class AppLifecycleObserver with WidgetsBindingObserver {
  final WidgetRef ref;
  Timer? _inactivityTimer;
  DateTime? _pausedAt;
  bool _locking = false;

  AppLifecycleObserver(this.ref) {
    WidgetsBinding.instance.addObserver(this);
    resetInactivityTimer();
  }

  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _inactivityTimer?.cancel();
  }

  void resetInactivityTimer() {
    _inactivityTimer?.cancel();
    final timeoutSec = ref.read(autoLockTimeoutProvider);
    if (timeoutSec <= 0) return;
    _inactivityTimer = Timer(Duration(seconds: timeoutSec), () {
      _lockVault();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Only lock when the app is actually placed in the background (paused/hidden).
    // Inactive state occurs during transient system overlays (BiometricPrompt,
    // autofill sheets, keyboard) and must NOT lock.
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      _pausedAt = DateTime.now();
      _inactivityTimer?.cancel();
      // Clear the clipboard immediately when backgrounding so a copied
      // password is not readable by other apps during the lock delay.
      _clearClipboardIfOurs();
      final timeoutSec = ref.read(autoLockTimeoutProvider);
      if (timeoutSec == 0) {
        _lockVault();
      } else if (timeoutSec > 0) {
        _inactivityTimer = Timer(Duration(seconds: timeoutSec), () {
          _lockVault();
        });
      }
    } else if (state == AppLifecycleState.resumed) {
      final paused = _pausedAt;
      if (paused != null) {
        final timeoutSec = ref.read(autoLockTimeoutProvider);
        if (timeoutSec == 0 || (timeoutSec > 0 && DateTime.now().difference(paused).inSeconds >= timeoutSec)) {
          _lockVault();
          _pausedAt = null;
          return;
        }
      }
      _pausedAt = null;
      resetInactivityTimer();
    }
  }

  /// Best-effort clipboard clear: only wipes if the clipboard still holds
  /// the value NexxPass last wrote.  Other apps' copies are left untouched.
  void _clearClipboardIfOurs() {
    unawaited(ClipboardService.instance.clearNow());
  }

  Future<void> _lockVault() async {
    if (!VaultService.instance.isUnlocked() || _locking) return;
    
    // Check if we are in an autofill unlock session before locking
    try {
      final isAutofill = await AutofillPlatformService.instance.isAutofillUnlock();
      if (isAutofill) {
        debugPrint('AppLifecycleObserver: Suppressing lock due to active autofill unlock session');
        return;
      }
    } catch (_) {}

    _locking = true;
    try {
      await VaultService.instance.lockVault();
    } catch (_) {
      // Lock must not crash the app even if Rust throws.
    }
    ref.read(isUnlockedProvider.notifier).state = false;
    ref.read(recordsProvider.notifier).state = [];
    ref.read(searchQueryProvider.notifier).state = '';
    try {
      ref.read(appRouterProvider).go('/unlock');
    } catch (_) {
      // Navigation may fail if the widget tree is disposed.
    } finally {
      _locking = false;
    }
  }
}
