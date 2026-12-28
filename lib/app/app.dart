import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/constants/app_constants.dart';
import '../features/authentication/providers/auth_provider.dart'  ;
import '../features/autofill/external_lock.dart';
import '../features/autofill/external_unlock.dart';
import '../features/biometric/providers/biometric_providers.dart';
import '../features/settings/providers/settings_provider.dart';
import '../features/vault/providers/vault_provider.dart';
import '../services/browser_extension_bridge.dart';
import '../services/platform_service.dart';
import '../services/sync/sync_engine.dart';
import '../services/system_theme_service.dart';
import '../services/vault_service.dart';
import 'lifecycle_observer.dart';
import 'router.dart';
import 'theme.dart';
import 'vault_lock.dart';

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
    // Initialize macOS system appearance & accent color listener
    SystemThemeService.init();
    SystemThemeService.onLockVaultCommand = _handleGlobalLockVault;
    // Bridge incoming browser extension & menu bar unlock requests to VaultService
    BrowserExtensionBridge.init(
      onUnlocked: () {
        ref.read(isUnlockedProvider.notifier).state = true;
        _lifecycleObserver.noteExternalUnlock();
        unawaited(_syncUnlockedVaultAndRoute());
      },
      onLocked: _handleGlobalLockVault,
      onRecordsChanged: () => unawaited(_refreshRecordsFromExternalChange()),
    );
    // The native AutoFill / passkey prompts unlock the vault from outside the
    // unlock screen; flip the same provider the router and unlock screen use
    // so the rest of the app agrees the vault is open.
    ExternalUnlock.onUnlocked = () {
      ref.read(isUnlockedProvider.notifier).state = true;
      _lifecycleObserver.noteExternalUnlock();
    };
    ExternalLock.onLocked = _handleExternalLock;
    SyncEngine.instance.localVaultWipedNotifier.addListener(
      _handleLocalVaultWiped,
    );
    // Apply the saved screen capture setting on launch: FLAG_SECURE on
    // Android, hidden-from-capture windows on macOS.
    unawaited(
      PlatformService.setSecureFlag(ref.read(flagSecureEnabledProvider)),
    );
    if (kIsWeb || !Platform.isMacOS) {
      // Register NexxPass with the system as a credential-transfer export
      // source (Android 16+), so other password managers can pull credentials
      // out. The actual export stays gated behind unlock + confirmation.
      unawaited(PlatformService.registerCredentialExport());
    }
    // Register the vault path with the Rust core (locked-state biometric
    // queries run before any session) and probe biometric availability.
    unawaited(() async {
      try {
        await VaultService.instance.registerDbPath();
        final exists = await VaultService.instance.vaultExists();
        unawaited(PlatformService.setVaultExists(exists));
        await refreshBiometricState(ref);
      } catch (_) {
        // Non-fatal: biometric state will be probed again on next interaction.
      }
    }());
  }

  @override
  void dispose() {
    SyncEngine.instance.localVaultWipedNotifier.removeListener(
      _handleLocalVaultWiped,
    );
    if (SystemThemeService.onLockVaultCommand == _handleGlobalLockVault) {
      SystemThemeService.onLockVaultCommand = null;
    }
    if (ExternalLock.onLocked == _handleExternalLock) {
      ExternalLock.onLocked = null;
    }
    _lifecycleObserver.dispose();
    super.dispose();
  }

  void _handleLocalVaultWiped() {
    if (!SyncEngine.instance.localVaultWipedNotifier.value) return;
    SyncEngine.instance.localVaultWipedNotifier.value = false;
    if (!mounted) return;
    ref.read(recordsProvider.notifier).state = const [];
    ref.read(isUnlockedProvider.notifier).state = false;
    ref.read(vaultExistsProvider.notifier).state = false;
    ref.read(syncEnabledProvider.notifier).state = false;
    ref.read(appRouterProvider).go('/onboarding');
  }

  void _handleGlobalLockVault() {
    unawaited(() async {
      await closeVaultSession();
      if (mounted) {
        finishVaultLock(ref.read);
      }
    }());
  }

  /// Handles locks initiated outside the main UI (Rust lazy deadline expiry,
  /// Android `ACTION_SCREEN_OFF`, macOS screen lock/sleep, or epoch advance).
  void _handleExternalLock() {
    if (!mounted) return;
    unawaited(closeVaultSession());
    finishVaultLock(ref.read);
  }

  Future<void> _refreshRecordsFromExternalChange() async {
    if (!mounted || !VaultService.instance.isUnlocked()) return;
    try {
      final records = await VaultService.instance.listRecords();
      if (!mounted) return;
      ref.read(recordsProvider.notifier).state = records;
    } catch (_) {}
  }

  Future<void> _syncUnlockedVaultAndRoute() async {
    try {
      final records = await VaultService.instance.listRecords();
      if (!mounted) return;
      ref.read(recordsProvider.notifier).state = records;
    } catch (_) {}
    if (!mounted) return;
    final router = ref.read(appRouterProvider);
    final path = router.routerDelegate.currentConfiguration.uri.path;
    if (path == '/unlock') {
      router.go('/vault');
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<bool>(isUnlockedProvider, (_, unlocked) {
      if (unlocked) {
        unawaited(PlatformService.setVaultExists(true));
        _lifecycleObserver.syncPolicy();
      }
      unawaited(PlatformService.setVaultUnlocked(unlocked));
      if (unlocked) {
        unawaited(BrowserExtensionBridge.syncMenuBarItems());
      } else {
        BrowserExtensionBridge.revokeSession();
      }
    });
    ref.listen<int>(autoLockTimeoutProvider, (_, _) {
      _lifecycleObserver.syncPolicy();
    });
    ref.listen<bool>(lockOnScreenLockProvider, (_, _) {
      _lifecycleObserver.syncPolicy();
    });
    ref.listen(recordsProvider, (_, _) {
      if (ref.read(isUnlockedProvider)) {
        unawaited(BrowserExtensionBridge.syncMenuBarItems());
      }
    });
    final router = ref.watch(appRouterProvider);
    final themeMode = ref.watch(themeModeProvider);
    final accentColor = ref.watch(accentColorProvider);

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
      child: Directionality(
        // The Stack wraps MaterialApp from outside, so it (and the ceremony
        // overlay, which is not inside the navigator) needs its own
        // directionality. MaterialApp re-establishes this inside the tree.
        textDirection: TextDirection.ltr,
        child: MaterialApp.router(
          title: AppConstants.appName,
          debugShowCheckedModeBanner: false,
          scrollBehavior: const MaterialScrollBehavior().copyWith(
            scrollbars: false,
          ),
          theme: AppTheme.build(
            brightness: Brightness.light,
            accentColor: accentColor,
          ),
          darkTheme: AppTheme.build(
            brightness: Brightness.dark,
            accentColor: accentColor,
          ),
          themeMode: themeMode,
          routerConfig: router,
        ),
      ),
    );
  }
}
