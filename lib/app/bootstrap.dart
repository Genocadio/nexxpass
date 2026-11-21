import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/constants/settings_store.dart';
import '../core/rust/frb_generated.dart';
import '../core/utils/perf_log.dart';
import '../features/autofill/autofill_bridge.dart';
import '../features/passkey/passkey_ceremony.dart';
import '../features/vault/providers/vault_provider.dart';
import '../services/browser_extension_bridge.dart';
import '../services/platform_service.dart';
import '../services/sync/sync_engine.dart';
import '../services/vault_service.dart';
import 'app.dart';
import 'theme.dart';

/// Startup gate around [NexxPassApp].
///
/// `main()` used to `await SettingsStore.init()` and `RustLib.init()` before
/// the first `runApp`, so a slow (or wedged) plugin/native load left the user
/// staring at a blank launch screen with no way out but a force kill. This
/// widget renders a frame immediately, performs the same initialization behind
/// a spinner, and — if it does not finish in time — offers a retry instead of
/// hanging. The initializer stays idempotent: [registerAutofillBridgeHandler]
/// simply replaces its handler, and `RustLib.init`/`SettingsStore.init` are
/// safe to call again after a failure.
class NexxPassBootstrap extends StatefulWidget {
  const NexxPassBootstrap({super.key});

  @override
  State<NexxPassBootstrap> createState() => _NexxPassBootstrapState();
}

class _NexxPassBootstrapState extends State<NexxPassBootstrap> {
  static const _settingsTimeout = Duration(seconds: 10);
  static const _rustTimeout = Duration(seconds: 30);

  bool _ready = false;
  bool _booting = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _boot();
  }

  Future<void> _boot() async {
    if (_booting) return;
    final bootSw = Stopwatch()..start();
    // Breadcrumbs matter here: a white screen gives no clue whether Dart ran
    // at all, whether a step hung, or whether the timeout fired. Each step
    // announces itself so a `logcat` capture is conclusive.
    debugPrint('[Bootstrap] boot start');
    setState(() {
      _booting = true;
      _failed = false;
    });
    try {
      await Future.wait<void>([
        SettingsStore.init().timeout(_settingsTimeout).then((_) {
          debugPrint('[Bootstrap] settings ready');
          perfLog('bootstrap.settingsReady in ${bootSw.elapsedMilliseconds}ms');
        }),
        if (!RustLib.instance.initialized)
          RustLib.init().timeout(_rustTimeout).then((_) {
            debugPrint('[Bootstrap] rust ready');
            perfLog('bootstrap.rustReady in ${bootSw.elapsedMilliseconds}ms');
          }),
      ]);
      if (RustLib.instance.initialized) {
        debugPrint('[Bootstrap] rust ready');
      }
      // On desktop hot-restart, Dart state resets to locked while the native
      // Rust dylib's static session stays unlocked in process memory — leaving
      // the browser extension and menu bar stuck in "unlocked" mode until the
      // user manually relocks. Reconcile native state with the fresh isolate.
      if (!kIsWeb &&
          (Platform.isMacOS || Platform.isWindows || Platform.isLinux)) {
        if (VaultService.instance.isUnlocked()) {
          try {
            await VaultService.instance.lockVault();
          } catch (_) {}
        }
        BrowserExtensionBridge.revokeSession();
        unawaited(PlatformService.setVaultUnlocked(false));
      }
      // Serve autofill queries from the main engine's isolate so the
      // AutofillService can reach the Rust bridge without a background engine.
      registerAutofillBridgeHandler();
      // Serve passkey ceremonies from the main engine's isolate. The Kotlin
      // credential provider delivers requests through the passkey channel;
      // registering here (right after the Rust bridge is up) means the
      // handler answers on the first invoke, before any UI has mounted —
      // the ceremony controller runs headless until the overlay watches it.
      registerPasskeyChannelHandler();
      // Seed the router's vault-existence answer so its redirect can stay
      // synchronous — it used to await a disk probe on every navigation.
      // Bounded, because startup must never hang on a slow plugin call.
      if (mounted) {
        try {
          final container = ProviderScope.containerOf(context, listen: false);
          container
              .read(vaultExistsProvider.notifier)
              .state = await VaultService.instance.vaultExists().timeout(
            const Duration(seconds: 2),
          );
        } catch (_) {
          // Unknown → the redirect lets the route through and the screen
          // reports any real failure, exactly as the old probe did.
        }
      }
      if (!mounted) {
        debugPrint('[Bootstrap] discarded: widget unmounted before ready');
        return;
      }
      setState(() {
        _ready = true;
        _booting = false;
      });
      debugPrint('[Bootstrap] ready');
      perfLog('bootstrap.ready in ${bootSw.elapsedMilliseconds}ms');
      SyncEngine.instance.initialize();
    } catch (error, stack) {
      debugPrint('[Bootstrap] startup failed: $error\n$stack');
      if (!mounted) return;
      setState(() {
        _failed = true;
        _booting = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_ready) return const NexxPassApp();
    return MaterialApp(
      title: 'NexxPass',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: ThemeMode.system,
      home: Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_booting) ...[
                  const CircularProgressIndicator(),
                  const SizedBox(height: 24),
                  const Text('Starting NexxPass…'),
                ] else if (_failed) ...[
                  const Icon(Icons.error_outline, size: 48),
                  const SizedBox(height: 16),
                  const Text(
                    'NexxPass could not finish starting up.',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 24),
                  FilledButton(
                    onPressed: _boot,
                    child: const Text('Try again'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
