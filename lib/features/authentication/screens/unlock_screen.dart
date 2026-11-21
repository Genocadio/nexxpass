import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../services/vault_service.dart';
import '../../../core/errors/vault_errors.dart';
import '../providers/auth_provider.dart';
import '../../vault/providers/vault_provider.dart';
import '../../biometric/biometric_unlock_service.dart';
import '../../biometric/providers/biometric_providers.dart';
import '../../autofill/autofill_bridge.dart';
import '../../autofill/autofill_platform_service.dart';
import '../../../widgets/app_logo.dart';
import '../../../widgets/desktop_auth_card.dart';
import '../../../widgets/desktop_title_bar.dart';

class UnlockScreen extends ConsumerStatefulWidget {
  const UnlockScreen({super.key});

  @override
  ConsumerState<UnlockScreen> createState() => _UnlockScreenState();
}

class _UnlockScreenState extends ConsumerState<UnlockScreen> {
  /// A hard ceiling on one biometric attempt. The native prompt is expected
  /// to answer well before this; if it does not (a wedged prompt, a keyguard
  /// transition that never resolved), the attempt fails cleanly and the master
  /// password path stays usable instead of spinning forever.
  static const _biometricTimeout = Duration(seconds: 60);

  final _passwordController = TextEditingController();
  bool _obscurePassword = true;
  String? _errorMessage;
  bool _biometricAttempted = false;

  /// Guards against a second prompt being raised while one is in flight — two
  /// concurrent BiometricPrompts confuse each other and neither resolves.
  bool _biometricInFlight = false;

  /// Guards the password path: the Unlock *button* is disabled while loading,
  /// but the field's `onSubmitted` is not — pressing the keyboard's done key
  /// used to start a second Argon2id derivation (64 MiB × 3) in parallel.
  bool _passwordInFlight = false;

  @override
  void initState() {
    super.initState();
    _passwordController.addListener(_onPasswordChanged);
    // Biometric quick-unlock is offered when enrolled, available, and the
    // re-verification policy does not demand the master password.
    unawaited(_maybeAutoPromptBiometric());
  }

  void _onPasswordChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _passwordController.removeListener(_onPasswordChanged);
    _passwordController.dispose();
    super.dispose();
  }

  /// Waits until the activity is actually resumed, then lets one frame render.
  ///
  /// Returning from the phone lock screen leaves the activity `inactive` for a
  /// beat, and a prompt raised during that transition can never complete —
  /// which is what wedged the unlock spinner until a force kill. Returns false
  /// when the app is still transitioning or has gone back to the background, so
  /// no prompt is raised and the master-password form (and the manual
  /// quick-unlock button) stay available.
  Future<bool> _waitForResume() async {
    // Yield once so a freshly-pushed route finishes its own frame first.
    await Future<void>.delayed(Duration.zero);
    for (var i = 0; i < 20; i++) {
      if (!mounted) return false;
      final state = WidgetsBinding.instance.lifecycleState;
      if (state == null || state == AppLifecycleState.resumed) {
        // Frame-based, not a wall-clock delay: the resume transition renders
        // at least one frame before the prompt borrows the Activity.
        await WidgetsBinding.instance.endOfFrame;
        return mounted;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    return false;
  }

  Future<void> _maybeAutoPromptBiometric() async {
    // Do not raise the prompt mid-transition (e.g. just back from the phone
    // lock screen); wait for a stable resumed state first.
    if (!await _waitForResume()) return;
    // A re-entry to the unlock screen requires an explicit unlock event
    // (biometric or master password) and must never silently enter the vault.
    await refreshBiometricState(ref);
    if (!mounted) return;
    final available = ref.read(biometricAvailableProvider);
    final enrolled = ref.read(biometricEnrolledProvider);
    if (!available || !enrolled || _biometricAttempted) return;
    final requiresMaster = await VaultService.instance.requiresMasterPassword();
    if (requiresMaster) return;
    if (!mounted) return;
    _biometricAttempted = true;
    await _attemptBiometricUnlock();
  }

  Future<void> _attemptBiometricUnlock() async {
    if (_biometricInFlight) return;
    _biometricInFlight = true;
    final loading = ref.read(authLoadingProvider.notifier);
    loading.state = true;
    setState(() => _errorMessage = null);

    final service = ref.read(biometricUnlockServiceProvider);
    try {
      // 1) Unseal S from the Keystore (no plaintext leaves native auth).
      final meta = await VaultService.instance.loadBiometricMeta();
      if (meta == null) {
        throw const BiometricInvalidatedException(
          'No stored quick-unlock enrolment.',
        );
      }
      final secret = await service
          .unlock(iv: meta.gcmIv, wrappedSecret: meta.wrappedSecret)
          .timeout(_biometricTimeout);
      // 2) Hand S to the Rust core which opens the session and zeroizes S.
      try {
        await VaultService.instance.unlockWithBiometricSecret(secret);
      } finally {
        try {
          secret.fillRange(0, secret.length, 0);
        } catch (_) {}
      }
      await _onUnlocked();
    } on TimeoutException {
      // The prompt never answered. Free the UI so the user can fall back to
      // the master password rather than staring at a stuck spinner.
      if (mounted) {
        setState(
          () => _errorMessage =
              'Biometric unlock did not complete. Enter your master password.',
        );
      }
    } on BiometricInvalidatedException catch (e) {
      // Keystore key is dead — tear the enrolment down cleanly.
      await _teardownInvalidated();
      if (mounted) setState(() => _errorMessage = e.message);
    } on BiometricCancelledException {
      // User dismissed — leave the master-password path available.
      if (mounted) {
        setState(() => _errorMessage = null);
      }
    } on BiometricLockoutException {
      if (mounted) {
        setState(
          () => _errorMessage =
              'Too many attempts. Enter your master password to unlock.',
        );
      }
    } on BiometricException catch (e) {
      if (mounted) setState(() => _errorMessage = e.message);
    } on VaultError catch (e) {
      if (mounted) setState(() => _errorMessage = e.userMessage);
    } finally {
      _biometricInFlight = false;
      // The notifier was captured before the first await: reading `ref` here
      // could run after this widget was disposed (auto-lock, route change).
      loading.state = false;
    }
  }

  Future<void> _onUnlocked() async {
    if (!mounted) return;
    ref.read(isUnlockedProvider.notifier).state = true;
    final recordsStarted = Stopwatch()..start();
    try {
      final records = await VaultService.instance.listRecords();
      if (!mounted) return;
      ref.read(recordsProvider.notifier).state = records;
      debugPrint(
        '[Unlock] records ready: ${records.length} rows in '
        '${recordsStarted.elapsedMilliseconds}ms',
      );
    } catch (_) {
      // Record listing failed — vault is still unlocked, show empty list.
      if (!mounted) return;
      ref.read(recordsProvider.notifier).state = [];
      debugPrint(
        '[Unlock] records failed after '
        '${recordsStarted.elapsedMilliseconds}ms',
      );
    }
    if (!mounted) return;

    final autofillStarted = Stopwatch()..start();
    final isAutofill = await AutofillPlatformService.instance
        .isAutofillUnlock();
    debugPrint(
      '[Unlock] autofill session check: $isAutofill in '
      '${autofillStarted.elapsedMilliseconds}ms',
    );
    if (isAutofill) {
      // Drain any credentials captured by the AutofillService while the vault
      // was locked (queued in SharedPreferences by onSaveRequest). They are
      // now safe to persist because the vault is unlocked.
      try {
        final pending = await processPendingAutofillSaves();
        // Captures that collide with an already-saved login — or that have no
        // default folder — need a decision this flow must not block on: the
        // user is waiting to be returned to the calling app. Put them back in
        // the queue so the next vault visit asks before writing.
        for (final conflict in pending.conflicts) {
          await AutofillPlatformService.instance.addPendingSave(
            jsonEncode(conflict.capture),
          );
        }
        for (final choice in pending.folderChoices) {
          await AutofillPlatformService.instance.addPendingSave(
            jsonEncode(choice.capture),
          );
        }
      } catch (_) {
        // Best-effort: a drain failure must not block the unlock return.
      }
      await AutofillPlatformService.instance.finishAutofillUnlock();
      return;
    }

    if (!mounted) return;
    context.go('/vault');
  }

  Future<void> _teardownInvalidated() async {
    final service = ref.read(biometricUnlockServiceProvider);
    try {
      await service.destroy();
    } catch (_) {}
    try {
      await VaultService.instance.clearBiometricMeta();
      await VaultService.instance.removeBiometricSlot();
    } catch (_) {}
    if (mounted) await refreshBiometricState(ref);
  }

  Future<void> _unlock() async {
    if (_passwordInFlight) return;
    final password = _passwordController.text;
    if (password.isEmpty) {
      if (mounted) {
        setState(() => _errorMessage = 'Please enter your master password.');
      }
      return;
    }

    _passwordInFlight = true;
    // Captured before the first await so the `finally` never touches `ref`
    // after this widget has been disposed.
    final loading = ref.read(authLoadingProvider.notifier);
    loading.state = true;
    if (mounted) setState(() => _errorMessage = null);

    try {
      final unlockStarted = Stopwatch()..start();
      final passwordBytes = encodeMasterPassword(password);
      final legacyBytes = encodeLegacyMasterPassword(password);
      final fallback = listEquals(passwordBytes, legacyBytes) ? null : legacyBytes;
      await VaultService.instance.unlockVault(passwordBytes, fallbackPassword: fallback);
      debugPrint(
        '[Unlock] master password accepted in '
        '${unlockStarted.elapsedMilliseconds}ms',
      );
      // passwordBytes zeroed inside unlockVault.
      await _onUnlocked();
    } on InvalidMasterPasswordError {
      // Generic message — no hint about which check failed.
      if (mounted) {
        setState(() => _errorMessage = 'Incorrect password. Please try again.');
      }
    } on UnlockThrottledError catch (e) {
      // Deliberately not merged with the wrong-password branch above: the
      // attempt was refused *before* any key derivation ran, so telling the
      // user to check their typing would be a lie. `userMessage` carries the
      // remaining wait.
      if (mounted) setState(() => _errorMessage = e.userMessage);
    } on VaultIntegrityError catch (e) {
      if (mounted) setState(() => _errorMessage = e.userMessage);
    } on VaultError catch (e) {
      if (mounted) setState(() => _errorMessage = e.userMessage);
    } catch (_) {
      if (mounted) {
        setState(() => _errorMessage = 'Could not unlock the vault.');
      }
    } finally {
      _passwordInFlight = false;
      loading.state = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isMac = !kIsWeb && Platform.isMacOS;
    final isLoading = ref.watch(authLoadingProvider);
    final hasText = _passwordController.text.isNotEmpty;
    final canUseBiometrics =
        ref.watch(biometricAvailableProvider) &&
        ref.watch(biometricEnrolledProvider);

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyB, meta: true): () {
          if (canUseBiometrics) _attemptBiometricUnlock();
        },
        const SingleActivator(LogicalKeyboardKey.keyB, control: true): () {
          if (canUseBiometrics) _attemptBiometricUnlock();
        },
      },
      child: Scaffold(
      appBar: const DesktopTitleBar(title: 'NexxPass'),
      body: SafeArea(
        child: DesktopAuthCard(
          maxWidth: 420,
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
              child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                const AppLogo(
                  size: 72,
                ),
                const SizedBox(height: 24),
                Text('NexxPass', style: theme.textTheme.headlineMedium),
                const SizedBox(height: 28),
                TextField(
                  controller: _passwordController,
                  obscureText: _obscurePassword,
                  autofocus: true,
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) => _unlock(),
                  decoration: InputDecoration(
                    labelText: 'Master password',
                    hintText: isMac ? 'Enter master password' : null,
                    filled: true,
                    fillColor: isMac
                        ? (isDark
                            ? const Color(0xFF1E1E26).withValues(alpha: 0.75)
                            : Colors.white.withValues(alpha: 0.90))
                        : null,
                    contentPadding: isMac
                        ? const EdgeInsets.symmetric(horizontal: 14, vertical: 14)
                        : null,
                    border: isMac
                        ? OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide(
                              color: isDark
                                  ? Colors.white.withValues(alpha: 0.16)
                                  : Colors.black.withValues(alpha: 0.14),
                              width: 1.0,
                            ),
                          )
                        : null,
                    enabledBorder: isMac
                        ? OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide(
                              color: isDark
                                  ? Colors.white.withValues(alpha: 0.16)
                                  : Colors.black.withValues(alpha: 0.14),
                              width: 1.0,
                            ),
                          )
                        : null,
                    focusedBorder: isMac
                        ? OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide(
                              color: theme.colorScheme.primary,
                              width: 2.0,
                            ),
                          )
                        : null,
                    suffixIcon: Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: _obscurePassword
                                ? 'Show password'
                                : 'Hide password',
                            icon: Icon(
                              _obscurePassword
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                              size: 20,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                            onPressed: () => setState(
                              () => _obscurePassword = !_obscurePassword,
                            ),
                          ),
                          const SizedBox(width: 2),
                          if (isLoading)
                            Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 8),
                              child: SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: theme.colorScheme.primary,
                                ),
                              ),
                            )
                          else if (hasText)
                            Material(
                              color: theme.colorScheme.primary,
                              elevation: 2,
                              shadowColor: theme.colorScheme.primary
                                  .withValues(alpha: 0.4),
                              shape: const CircleBorder(),
                              clipBehavior: Clip.antiAlias,
                              child: InkWell(
                                key: const Key('unlock_submit_button'),
                                onTap: _unlock,
                                child: Tooltip(
                                  message: 'Unlock',
                                  child: SizedBox(
                                    width: 40,
                                    height: 40,
                                    child: Icon(
                                      Icons.arrow_forward_rounded,
                                      color: theme.colorScheme.onPrimary,
                                      size: 22,
                                    ),
                                  ),
                                ),
                              ),
                            )
                          else if (canUseBiometrics)
                            Material(
                              color: theme.colorScheme.primary,
                              elevation: 2,
                              shadowColor: theme.colorScheme.primary
                                  .withValues(alpha: 0.4),
                              shape: const CircleBorder(),
                              clipBehavior: Clip.antiAlias,
                              child: InkWell(
                                key: const Key('unlock_biometric_button'),
                                onTap: _attemptBiometricUnlock,
                                child: Tooltip(
                                  message: 'Unlock with biometrics',
                                  child: SizedBox(
                                    width: 40,
                                    height: 40,
                                    child: Icon(
                                      Icons.fingerprint_rounded,
                                      color: theme.colorScheme.onPrimary,
                                      size: 24,
                                    ),
                                  ),
                                ),
                              ),
                            )
                          else
                            Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 6),
                              child: SizedBox(
                                width: 36,
                                height: 36,
                                child: Center(
                                  child: Icon(
                                    Icons.lock_outline_rounded,
                                    color: isDark
                                        ? Colors.white
                                        : const Color(0xFF111114),
                                    size: 20,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                if (isLoading) ...[
                  const SizedBox(height: 12),
                  Text(
                    'Deriving key…',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
                if (_errorMessage != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _errorMessage!,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    ),
    ),
  );
}
}
