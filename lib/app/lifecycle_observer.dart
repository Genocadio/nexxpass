import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../features/authentication/providers/auth_provider.dart';
import '../features/settings/providers/settings_provider.dart';
import '../features/vault/providers/vault_provider.dart';
import '../services/vault_service.dart';

/// Monitors app lifecycle and locks vault on background / inactivity timeout.
class AppLifecycleObserver with WidgetsBindingObserver {
  final WidgetRef ref;
  Timer? _inactivityTimer;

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
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      _lockVault();
    } else if (state == AppLifecycleState.resumed) {
      resetInactivityTimer();
    }
  }

  Future<void> _lockVault() async {
    if (VaultService.instance.isUnlocked()) {
      await VaultService.instance.lockVault();
      ref.read(isUnlockedProvider.notifier).state = false;
      ref.read(recordsProvider.notifier).state = [];
    }
  }
}
