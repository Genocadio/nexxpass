import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../app/router.dart';
import '../features/authentication/providers/auth_provider.dart';
import '../features/settings/providers/settings_provider.dart';
import '../features/vault/providers/vault_provider.dart';
import '../services/vault_service.dart';

/// Monitors app lifecycle and locks vault on background / inactivity timeout.
///
/// On lock, the observer:
///   1. Calls [VaultService.lockVault] to zeroize the DEK.
///   2. Clears auth and vault providers.
///   3. Navigates to `/unlock` and clears the nav stack.
class AppLifecycleObserver with WidgetsBindingObserver {
  final WidgetRef ref;
  Timer? _inactivityTimer;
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
    _inactivityTimer = Timer(Duration(seconds: timeoutSec), () {
      _lockVault();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _lockVault();
    } else if (state == AppLifecycleState.resumed) {
      resetInactivityTimer();
    }
  }

  Future<void> _lockVault() async {
    if (!VaultService.instance.isUnlocked() || _locking) return;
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
