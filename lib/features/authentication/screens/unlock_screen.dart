import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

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
import '../../../widgets/ambient_auth_backdrop.dart';
import '../../../widgets/app_logo.dart';
import '../../../widgets/desktop_title_bar.dart';
import '../../../widgets/macos_ui_ref_kit.dart';

class UnlockScreen extends ConsumerStatefulWidget {
  const UnlockScreen({super.key});

  @override
  ConsumerState<UnlockScreen> createState() => _UnlockScreenState();
}

class _UnlockScreenState extends ConsumerState<UnlockScreen>
    with TickerProviderStateMixin {
  /// A hard ceiling on one biometric attempt. The native prompt is expected
  /// to answer well before this; if it does not (a wedged prompt, a keyguard
  /// transition that never resolved), the attempt fails cleanly and the master
  /// password path stays usable instead of spinning forever.
  static const _biometricTimeout = Duration(seconds: 60);

  final _passwordController = TextEditingController();
  bool _obscurePassword = true;
  String? _errorMessage;
  bool _biometricAttempted = false;
  bool _unlockSucceeded = false;

  late final AnimationController _breathController;
  late final AnimationController _spinController;
  late final AnimationController _shakeController;

  bool get _isTestEnv =>
      !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');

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
    _breathController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 3400),
    );
    if (!_isTestEnv) {
      _breathController.repeat(reverse: true);
    }
    _spinController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );
    _shakeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 380),
    );
    _passwordController.addListener(_onPasswordChanged);
    // Biometric quick-unlock is offered when enrolled, available, and the
    // re-verification policy does not demand the master password.
    unawaited(_maybeAutoPromptBiometric());
  }

  void _triggerErrorShake() {
    if (!mounted) return;
    _shakeController.forward(from: 0);
  }

  void _onPasswordChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _breathController.dispose();
    _spinController.dispose();
    _shakeController.dispose();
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
    setState(() => _unlockSucceeded = true);
    if (!_isTestEnv) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      if (!mounted) return;
    }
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
        _triggerErrorShake();
      }
    } on UnlockThrottledError catch (e) {
      // Deliberately not merged with the wrong-password branch above: the
      // attempt was refused *before* any key derivation ran, so telling the
      // user to check their typing would be a lie. `userMessage` carries the
      // remaining wait.
      if (mounted) {
        setState(() => _errorMessage = e.userMessage);
        _triggerErrorShake();
      }
    } on VaultIntegrityError catch (e) {
      if (mounted) {
        setState(() => _errorMessage = e.userMessage);
        _triggerErrorShake();
      }
    } on VaultError catch (e) {
      if (mounted) {
        setState(() => _errorMessage = e.userMessage);
        _triggerErrorShake();
      }
    } catch (_) {
      if (mounted) {
        setState(() => _errorMessage = 'Could not unlock the vault.');
        _triggerErrorShake();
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
    final isMac =
        !kIsWeb &&
        (Platform.isMacOS || theme.platform == TargetPlatform.macOS);
    final accent = isMac ? MacosUiTokens.accent(isDark) : theme.colorScheme.primary;
    final skipBlur = !kIsWeb && Platform.isAndroid;
    final isLoading = ref.watch(authLoadingProvider);
    final hasText = _passwordController.text.isNotEmpty;
    final canUseBiometrics =
        ref.watch(biometricAvailableProvider) &&
        ref.watch(biometricEnrolledProvider);

    if (isLoading && !_spinController.isAnimating && !_isTestEnv) {
      _spinController.repeat();
    } else if (!isLoading && _spinController.isAnimating) {
      _spinController.stop();
      _spinController.reset();
    }

    final statusSubtitle = _unlockSucceeded
        ? 'Vault unlocked'
        : isLoading
        ? 'Unlocking vault…'
        : canUseBiometrics
        ? (isMac ? 'Empty field uses Touch ID' : 'Biometric ready · Encrypted locally')
        : 'Vault locked · Encrypted locally';

    final cardSurface = Container(
      constraints: BoxConstraints(maxWidth: isMac ? 380 : 400),
      padding: isMac
          ? const EdgeInsets.fromLTRB(32, 38, 32, 32)
          : const EdgeInsets.fromLTRB(24, 30, 24, 26),
      decoration: BoxDecoration(
        color: isDark
            ? const Color(0xFF141622).withValues(alpha: skipBlur ? 0.90 : 0.72)
            : Colors.white.withValues(alpha: skipBlur ? 0.94 : 0.78),
        borderRadius: BorderRadius.circular(28),
        border: Border.all(
          color: _unlockSucceeded
              ? const Color(0xFF22C55E).withValues(alpha: 0.55)
              : (isDark
                    ? Colors.white.withValues(alpha: 0.12)
                    : Colors.white.withValues(alpha: 0.85)),
          width: 1.0,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.45 : 0.10),
            blurRadius: skipBlur ? 18 : 34,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          _VaultSealHalo(
            isDark: isDark,
            isLoading: isLoading,
            hasError: _errorMessage != null,
            unlocked: _unlockSucceeded,
            primaryColor: accent,
            errorColor: theme.colorScheme.error,
            breathAnimation: _breathController,
            spinAnimation: _spinController,
            shakeAnimation: _shakeController,
            child: isMac
                ? Container(
                    width: 68,
                    height: 68,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: _unlockSucceeded
                          ? const Color(0xFF22C55E)
                          : accent,
                    ),
                    child: Icon(
                      _unlockSucceeded
                          ? Icons.lock_open_rounded
                          : Icons.lock_outline_rounded,
                      color: Colors.white,
                      size: 30,
                    ),
                  )
                : const AppLogo(size: 68),
          ),
          const SizedBox(height: 16),
          Text(
            isMac ? 'NexxPass is locked' : 'NexxPass',
            style: theme.textTheme.headlineMedium?.copyWith(
              fontSize: isMac ? 20 : null,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.4,
            ),
          ),
          if (!isMac) ...[
            const SizedBox(height: 6),
            Text(
              statusSubtitle,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
                color: _unlockSucceeded
                    ? const Color(0xFF22C55E)
                    : theme.colorScheme.onSurfaceVariant.withValues(
                        alpha: 0.85,
                      ),
              ),
            ),
          ],
          SizedBox(height: isMac ? 18 : 24),
          TextField(
            controller: _passwordController,
            obscureText: _obscurePassword,
            autofocus: true,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _unlock(),
            decoration: InputDecoration(
              labelText: isMac ? null : 'Master password',
              hintText: isMac ? 'Master password' : null,
              filled: true,
              fillColor: isDark
                  ? const Color(0xFF0E101A).withValues(alpha: 0.72)
                  : Colors.white.withValues(alpha: 0.86),
              contentPadding: isMac
                  ? const EdgeInsets.symmetric(horizontal: 18, vertical: 14)
                  : const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(isMac ? 999 : 24),
                borderSide: BorderSide(
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.14)
                      : Colors.black.withValues(alpha: 0.12),
                  width: 1.0,
                ),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(isMac ? 999 : 24),
                borderSide: BorderSide(
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.14)
                      : Colors.black.withValues(alpha: 0.12),
                  width: 1.0,
                ),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(isMac ? 999 : 24),
                borderSide: BorderSide(
                  color: accent,
                  width: 1.8,
                ),
              ),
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
                        padding: const EdgeInsets.symmetric(horizontal: 8),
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
                        color: accent,
                        elevation: 2,
                        shadowColor: accent.withValues(alpha: 0.4),
                        shape: const CircleBorder(),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          key: const Key('unlock_submit_button'),
                          onTap: _unlock,
                          child: Tooltip(
                            message: 'Unlock',
                            child: SizedBox(
                              width: isMac ? 36 : 40,
                              height: isMac ? 36 : 40,
                              child: Icon(
                                Icons.arrow_forward_rounded,
                                color: isMac
                                    ? Colors.white
                                    : theme.colorScheme.onPrimary,
                                size: 20,
                              ),
                            ),
                          ),
                        ),
                      )
                    else if (canUseBiometrics)
                      Material(
                        color: accent,
                        elevation: 2,
                        shadowColor: accent.withValues(alpha: 0.4),
                        shape: const CircleBorder(),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          key: const Key('unlock_biometric_button'),
                          onTap: _attemptBiometricUnlock,
                          child: Tooltip(
                            message: 'Unlock with biometrics',
                            child: SizedBox(
                              width: isMac ? 36 : 40,
                              height: isMac ? 36 : 40,
                              child: Icon(
                                Icons.fingerprint_rounded,
                                color: isMac
                                    ? Colors.white
                                    : theme.colorScheme.onPrimary,
                                size: 22,
                              ),
                            ),
                          ),
                        ),
                      )
                    else
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: SizedBox(
                          width: 36,
                          height: 36,
                          child: Center(
                            child: Icon(
                              Icons.lock_outline_rounded,
                              color: isDark
                                  ? Colors.white70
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
          if (isMac) ...[
            const SizedBox(height: 12),
            Text(
              statusSubtitle,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                fontSize: 12,
                color: _unlockSucceeded
                    ? const Color(0xFF22C55E)
                    : theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          if (_errorMessage != null) ...[
            const SizedBox(height: 12),
            Text(
              _errorMessage!,
              textAlign: TextAlign.center,
              style: TextStyle(color: theme.colorScheme.error, fontSize: 13),
            ),
          ],
        ],
      ),
    );

    final frostedCard = ClipRRect(
      borderRadius: BorderRadius.circular(28),
      child: skipBlur
          ? cardSurface
          : BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
              child: cardSurface,
            ),
    );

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
        backgroundColor: isDark
            ? const Color(0xFF0B0C12)
            : const Color(0xFFF7F8FC),
        extendBodyBehindAppBar: true,
        appBar: const DesktopTitleBar(
          title: 'NexxPass',
          transparent: true,
        ),
        body: Stack(
          fit: StackFit.expand,
          children: [
            AmbientAuthBackdrop(isDark: isDark),
            SafeArea(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 24,
                  ),
                  child: frostedCard,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Interactive seal halo around [AppLogo]:
/// - Idle: gentle breathing ring
/// - Unlocking: smooth spinning arc + subtle contraction
/// - Wrong password: damped horizontal shake + error ring tint
/// - Unlocked: crisp green pulse
class _VaultSealHalo extends StatelessWidget {
  final bool isDark;
  final bool isLoading;
  final bool hasError;
  final bool unlocked;
  final Color primaryColor;
  final Color errorColor;
  final Animation<double> breathAnimation;
  final Animation<double> spinAnimation;
  final Animation<double> shakeAnimation;
  final Widget child;

  const _VaultSealHalo({
    required this.isDark,
    required this.isLoading,
    required this.hasError,
    required this.unlocked,
    required this.primaryColor,
    required this.errorColor,
    required this.breathAnimation,
    required this.spinAnimation,
    required this.shakeAnimation,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final ringColor = unlocked
        ? const Color(0xFF22C55E)
        : hasError
        ? errorColor
        : (isDark
              ? const Color(0xFF818CF8)
              : primaryColor.withValues(alpha: 0.85));

    return AnimatedBuilder(
      animation: Listenable.merge([
        breathAnimation,
        spinAnimation,
        shakeAnimation,
      ]),
      builder: (context, logoChild) {
        // Damped horizontal shake on wrong password.
        final shakeT = shakeAnimation.value;
        final dx = shakeT > 0 && shakeT < 1
            ? math.sin(shakeT * math.pi * 6) * (1.0 - shakeT) * 9.0
            : 0.0;

        final breath = breathAnimation.value;
        final haloScale = unlocked
            ? 1.08
            : isLoading
            ? 0.94
            : 0.98 + (breath * 0.05);
        final haloAlpha = unlocked
            ? 0.42
            : isLoading
            ? 0.30
            : 0.14 + (breath * 0.12);

        return Transform.translate(
          offset: Offset(dx, 0),
          child: SizedBox(
            width: 108,
            height: 108,
            child: Stack(
              alignment: Alignment.center,
              children: [
                // Outer breathing halo ring
                AnimatedScale(
                  scale: haloScale,
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  child: Container(
                    width: 104,
                    height: 104,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: RadialGradient(
                        colors: [
                          ringColor.withValues(alpha: haloAlpha * 0.55),
                          ringColor.withValues(alpha: 0.0),
                        ],
                      ),
                      border: Border.all(
                        color: ringColor.withValues(alpha: haloAlpha),
                        width: unlocked ? 2.0 : 1.2,
                      ),
                    ),
                  ),
                ),
                // Spinning arc during KDF unlock
                if (isLoading)
                  Transform.rotate(
                    angle: spinAnimation.value * math.pi * 2,
                    child: CustomPaint(
                      size: const Size(94, 94),
                      painter: _SealArcPainter(color: ringColor),
                    ),
                  ),
                // Subtle contraction on the logo itself while unlocking
                AnimatedScale(
                  scale: unlocked
                      ? 1.04
                      : isLoading
                      ? 0.94
                      : 1.0,
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  child: logoChild,
                ),
              ],
            ),
          ),
        );
      },
      child: child,
    );
  }
}

class _SealArcPainter extends CustomPainter {
  final Color color;

  const _SealArcPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round
      ..shader = SweepGradient(
        startAngle: 0,
        endAngle: math.pi * 1.4,
        colors: [color.withValues(alpha: 0.0), color],
      ).createShader(rect);
    canvas.drawArc(rect.deflate(2), 0, math.pi * 1.25, false, paint);
  }

  @override
  bool shouldRepaint(covariant _SealArcPainter oldDelegate) =>
      oldDelegate.color != color;
}
