import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/constants/app_constants.dart';
import '../features/biometric/providers/biometric_providers.dart';
import '../features/settings/providers/settings_provider.dart';
import '../services/platform_service.dart';
import '../services/vault_service.dart';
import 'lifecycle_observer.dart';
import 'router.dart';
import 'theme.dart';

/// Root application widget for NexxPass.
class NexxPassApp extends ConsumerStatefulWidget {
  const NexxPassApp({super.key});

  @override
  ConsumerState<NexxPassApp> createState() => _NexxPassAppState();
}

class _NexxPassAppState extends ConsumerState<NexxPassApp> {
  late final AppLifecycleObserver _lifecycleObserver;

  @override
  void initState() {
    super.initState();
    _lifecycleObserver = AppLifecycleObserver(ref);
    // Apply the persisted FLAG_SECURE setting on launch (Android only).
    unawaited(
      PlatformService.setSecureFlag(ref.read(flagSecureEnabledProvider)),
    );
    // Register the vault path with the Rust core (locked-state biometric
    // queries run before any session) and probe biometric availability.
    unawaited(() async {
      try {
        await VaultService.instance.registerDbPath();
        await refreshBiometricState(ref);
      } catch (_) {
        // Non-fatal: biometric state will be probed again on next interaction.
      }
    }());
  }

  @override
  void dispose() {
    _lifecycleObserver.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(appRouterProvider);

    // Every pointer event is user activity: it restarts the auto-lock
    // inactivity window, and down/up also track whether a touch is currently
    // held so an expiring timer never locks mid-interaction.
    return Listener(
      onPointerDown: (_) => _lifecycleObserver.notePointerDown(),
      onPointerUp: (_) => _lifecycleObserver.notePointerUp(),
      onPointerCancel: (_) => _lifecycleObserver.notePointerUp(),
      onPointerMove: (_) => _lifecycleObserver.noteInteraction(),
      onPointerHover: (_) => _lifecycleObserver.noteInteraction(),
      onPointerSignal: (_) => _lifecycleObserver.noteInteraction(),
      behavior: HitTestBehavior.translucent,
      child: MaterialApp.router(
        title: AppConstants.appName,
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: ThemeMode.system,
        routerConfig: router,
      ),
    );
  }
}
