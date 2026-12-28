import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../services/vault_service.dart';
import '../../../app/tokens.dart';
import '../../../core/errors/vault_errors.dart';
import '../../../widgets/ambient_auth_backdrop.dart';
import '../../../widgets/filled_button_spinner.dart';
import '../../../widgets/app_logo.dart';
import '../../../widgets/floating_pill_header.dart';
import '../../../widgets/desktop_title_bar.dart';
import '../../../widgets/macos_ui_ref_kit.dart';
import '../../vault/providers/vault_provider.dart';
import '../providers/auth_provider.dart';
import '../../../core/utils/platform_ui.dart';
import '../../onboarding/setup_password_hold.dart';

class CreateVaultScreen extends ConsumerStatefulWidget {
  const CreateVaultScreen({super.key});

  @override
  ConsumerState<CreateVaultScreen> createState() => _CreateVaultScreenState();
}

class _CreateVaultScreenState extends ConsumerState<CreateVaultScreen> {
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();
  bool _obscurePassword = true;
  bool _obscureConfirm = true;
  bool _warningAcknowledged = false;
  String? _errorMessage;
  int _strengthScore = -1;
  String? _strengthCrackTime;
  String? _strengthFeedback;

  /// Debounce for the strength probe — it used to cross the FFI boundary on
  /// every keystroke.
  Timer? _strengthDebounce;
  int _strengthRequest = 0;

  @override
  void dispose() {
    _strengthDebounce?.cancel();
    _passwordController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  void _onPasswordChanged(String value) {
    _strengthDebounce?.cancel();
    if (value.isEmpty) {
      setState(() {
        _errorMessage = null;
        _strengthScore = -1;
        _strengthCrackTime = null;
        _strengthFeedback = null;
      });
      return;
    }
    if (_errorMessage != null) {
      setState(() => _errorMessage = null);
    }
    _strengthDebounce = Timer(
      const Duration(milliseconds: 250),
      () => _updateStrength(value),
    );
  }

  Future<void> _updateStrength(String value) async {
    if (value.isEmpty) return;
    // Monotonic request id: a slow reply for an earlier keystroke must not
    // overwrite the score of what the field actually holds now.
    final request = ++_strengthRequest;
    try {
      final report = await VaultService.instance.estimateStrength(value);
      if (!mounted || request != _strengthRequest) return;
      setState(() {
        _strengthScore = report.score;
        _strengthCrackTime = report.crackTimeDisplay;
        _strengthFeedback = report.feedback;
      });
    } on VaultError {
      // Strength estimation is advisory; a failure must not block the flow.
    }
  }

  Future<void> _createVault() async {
    // A second tap while the KDF runs would race two vault creations.
    if (ref.read(authLoadingProvider)) return;
    final password = _passwordController.text;
    final confirm = _confirmController.text;

    if (password.isEmpty) {
      setState(() => _errorMessage = 'Please enter a master password.');
      return;
    }
    if (password != confirm) {
      setState(() => _errorMessage = 'Passwords do not match.');
      return;
    }
    if (password.length < 8) {
      setState(() => _errorMessage = 'Password must be at least 8 characters.');
      return;
    }
    if (!_warningAcknowledged) {
      setState(() => _errorMessage = 'Please acknowledge the warning above.');
      return;
    }

    // Captured before the first await so the `finally` never touches `ref`
    // after this widget has been disposed.
    final loading = ref.read(authLoadingProvider.notifier);
    loading.state = true;
    if (mounted) setState(() => _errorMessage = null);

    try {
      // Route-on-exists: if a vault DB is already on disk (e.g. a stale
      // fixture or a previous creation), never surface a raw
      // "already exists" error to a fresh creator — send them to unlock.
      if (await VaultService.instance.vaultExists()) {
        if (!mounted) return;
        ref.read(isUnlockedProvider.notifier).state = false;
        context.go('/unlock');
        return;
      }

      // Convert password to bytes — NOT a Dart String passed to Rust.
      final passwordBytes = encodeMasterPassword(password);
      await VaultService.instance.createVault(passwordBytes);
      // passwordBytes is zeroed inside createVault after the call.
      // The router's cached answer just changed: without this, the next
      // navigation would still think there is no vault and bounce the user
      // back to onboarding.
      ref.read(vaultExistsProvider.notifier).state = true;

      if (!mounted) return;
      // Unlock immediately after creation — only reached on genuine success.
      try {
        final unlockBytes = encodeMasterPassword(password);
        await VaultService.instance.unlockVault(unlockBytes);
        if (!mounted) return;
        ref.read(isUnlockedProvider.notifier).state = true;
        // Every vault starts with one folder, so records, imports and
        // autofill saves always have somewhere to land. Best effort: a vault
        // without it still works, and the home screen offers "Add folder".
        try {
          final folderUuid = await VaultService.instance.addFolder(
            name: 'Personal',
            parentUuid: null,
          );
          debugPrint('[CreateVault] default folder $folderUuid');
        } catch (e) {
          debugPrint('[CreateVault] default folder not created: $e');
        }
        if (!mounted) return;
        // The setup step turns on quick unlock with this password, once,
        // without a second typing (SetupPasswordHold zeroes it after).
        SetupPasswordHold.hold(encodeMasterPassword(password));
        context.go('/setup');
      } on VaultError catch (e) {
        // Vault was created but unlock failed — show the error and let
        // the user retry from the unlock screen.
        if (!mounted) return;
        ref.read(isUnlockedProvider.notifier).state = false;
        debugPrint('[CreateVault] Post-create unlock failed: ${e.userMessage}');
        context.go('/unlock');
      } catch (e) {
        if (!mounted) return;
        ref.read(isUnlockedProvider.notifier).state = false;
        debugPrint('[CreateVault] Post-create unlock error: $e');
        context.go('/unlock');
      }
    } on VaultError catch (e) {
      if (mounted) setState(() => _errorMessage = e.userMessage);
    } catch (_) {
      if (mounted) {
        setState(() => _errorMessage = 'Could not create the vault.');
      }
    } finally {
      loading.state = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isLoading = ref.watch(authLoadingProvider);
    final isMacOS =
        !kIsWeb && (isMacOSUi || theme.platform == TargetPlatform.macOS);
    final accent = MacosUiTokens.accentOf(context);

    InputDecoration authFieldDecoration({
      required String label,
      required bool obscure,
      required VoidCallback onToggleObscure,
    }) {
      final radius = AppRadius.radiusSm;
      final idleBorder = OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide(
          color: isDark
              ? Colors.white.withValues(alpha: 0.14)
              : Colors.black.withValues(alpha: 0.12),
          width: 1.0,
        ),
      );
      return InputDecoration(
        labelText: label,
        filled: true,
        fillColor: isDark
            ? AppPalette.surfaceDark.withValues(alpha: 0.72)
            : Colors.white.withValues(alpha: 0.92),
        contentPadding: isMacOS
            ? const EdgeInsets.symmetric(horizontal: 18, vertical: 14)
            : const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
        border: idleBorder,
        enabledBorder: idleBorder,
        focusedBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(
            color: isMacOS ? accent : theme.colorScheme.primary,
            width: 1.8,
          ),
        ),
        suffixIcon: Padding(
          padding: EdgeInsets.only(right: isMacOS ? 6 : 0),
          child: IconButton(
            icon: Icon(
              obscure
                  ? Icons.visibility_off_outlined
                  : Icons.visibility_outlined,
              size: 20,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            onPressed: onToggleObscure,
          ),
        ),
      );
    }

    if (isMacOS) {
      return Scaffold(
        backgroundColor: isDark
            ? AppPalette.canvasDark
            : AppPalette.canvasLight,
        extendBodyBehindAppBar: true,
        appBar: const DesktopTitleBar(title: 'Create Vault', transparent: true),
        body: Stack(
          fit: StackFit.expand,
          children: [
            AmbientAuthBackdrop(isDark: isDark),
            SafeArea(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 20,
                  ),
                  child: FrostedAuthCard(
                    maxWidth: 500,
                    padding: const EdgeInsets.fromLTRB(30, 26, 30, 26),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const MacosStepProgressBar(
                          currentStep: 2,
                          totalSteps: 3,
                        ),
                        const SizedBox(height: 18),
                        Text(
                          'Choose a master password',
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.4,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'It encrypts your vault on this Mac. If you forget it, your data cannot be recovered.',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontSize: 13.5,
                            height: 1.4,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 20),
                        TextField(
                          controller: _passwordController,
                          obscureText: _obscurePassword,
                          textInputAction: TextInputAction.next,
                          onChanged: _onPasswordChanged,
                          decoration: authFieldDecoration(
                            label: 'Master password',
                            obscure: _obscurePassword,
                            onToggleObscure: () => setState(
                              () => _obscurePassword = !_obscurePassword,
                            ),
                          ),
                        ),
                        if (_strengthScore >= 0) ...[
                          const SizedBox(height: 10),
                          MacosStrengthSegments(
                            score: _strengthScore,
                            crackTime: _strengthCrackTime,
                          ),
                          if (_strengthFeedback != null &&
                              _strengthFeedback!.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              _strengthFeedback!,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ],
                        const SizedBox(height: 14),
                        TextField(
                          controller: _confirmController,
                          obscureText: _obscureConfirm,
                          textInputAction: TextInputAction.done,
                          onSubmitted: (_) {
                            if (!isLoading) _createVault();
                          },
                          decoration: authFieldDecoration(
                            label: 'Confirm master password',
                            obscure: _obscureConfirm,
                            onToggleObscure: () => setState(
                              () => _obscureConfirm = !_obscureConfirm,
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        // Compact zero-knowledge warning acknowledgement
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.errorContainer.withValues(
                              alpha: isDark ? 0.38 : 0.65,
                            ),
                            borderRadius: BorderRadius.circular(AppRadius.md),
                            border: Border.all(
                              color: theme.colorScheme.error.withValues(
                                alpha: 0.25,
                              ),
                            ),
                          ),
                          child: Material(
                            type: MaterialType.transparency,
                            child: CheckboxListTile(
                              value: _warningAcknowledged,
                              onChanged: (v) => setState(
                                () => _warningAcknowledged = v ?? false,
                              ),
                              title: Text(
                                'Important: If you forget this password, your data cannot be recovered.',
                                style: TextStyle(
                                  color: theme.colorScheme.onErrorContainer,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w500,
                                  height: 1.35,
                                ),
                              ),
                              controlAffinity: ListTileControlAffinity.leading,
                              contentPadding: EdgeInsets.zero,
                              dense: true,
                            ),
                          ),
                        ),
                        if (_errorMessage != null) ...[
                          const SizedBox(height: 10),
                          Text(
                            _errorMessage!,
                            style: TextStyle(
                              color: theme.colorScheme.error,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                        const SizedBox(height: 22),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            if (Navigator.of(context).canPop())
                              OutlinedButton(
                                onPressed: isLoading
                                    ? null
                                    : () => Navigator.of(context).maybePop(),
                                style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 20,
                                    vertical: 13,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(
                                      AppRadius.sm,
                                    ),
                                  ),
                                ),
                                child: const Text('Back'),
                              )
                            else
                              const SizedBox.shrink(),
                            FilledButton(
                              onPressed: isLoading ? null : _createVault,
                              style: FilledButton.styleFrom(
                                backgroundColor: accent,
                                foregroundColor: AppPalette.on(accent),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 26,
                                  vertical: 13,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(
                                    AppRadius.sm,
                                  ),
                                ),
                              ),
                              child: isLoading
                                  ? const Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        FilledButtonSpinner(size: 16),
                                        SizedBox(width: 10),
                                        Text('Creating vault…'),
                                      ],
                                    )
                                  : const Text(
                                      'Create Vault',
                                      style: TextStyle(
                                        fontSize: 14.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      backgroundColor: isDark ? AppPalette.canvasDark : AppPalette.canvasLight,
      extendBodyBehindAppBar: true,
      appBar: isMacOS
          ? const DesktopTitleBar(title: 'Create Vault', transparent: true)
          : const FloatingPillAppBar(title: 'Create Vault'),
      body: Stack(
        fit: StackFit.expand,
        children: [
          AmbientAuthBackdrop(isDark: isDark),
          SafeArea(
            top: isMacOS,
            child: Center(
              child: SingleChildScrollView(
                padding: isMacOS
                    ? const EdgeInsets.symmetric(horizontal: 20, vertical: 20)
                    : EdgeInsets.fromLTRB(
                        16,
                        floatingHeaderTopOffset(context),
                        16,
                        24,
                      ),
                child: FrostedAuthCard(
                  maxWidth: 460,
                  padding: const EdgeInsets.fromLTRB(24, 28, 24, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Center(
                        child: Padding(
                          padding: EdgeInsets.only(bottom: isMacOS ? 14 : 18),
                          child: Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              borderRadius: AppRadius.radiusSm,
                              color: isDark
                                  ? Colors.white.withValues(alpha: 0.04)
                                  : theme.colorScheme.primary.withValues(
                                      alpha: 0.05,
                                    ),
                              border: Border.all(
                                color: isDark
                                    ? Colors.white.withValues(alpha: 0.12)
                                    : theme.colorScheme.primary.withValues(
                                        alpha: 0.14,
                                      ),
                                width: 1.2,
                              ),
                            ),
                            child: AppLogo(size: isMacOS ? 52 : 60),
                          ),
                        ),
                      ),
                      Center(
                        child: Text(
                          'Choose a master password',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.3,
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Center(
                        child: Text(
                          'This password protects your entire vault. Choose something strong and memorable.',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontSize: 13,
                            height: 1.45,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      const SizedBox(height: 20),

                      // ── Warning ──────────────────────────────────────────────────────
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.errorContainer.withValues(
                            alpha: isDark ? 0.55 : 0.85,
                          ),
                          borderRadius: BorderRadius.circular(AppRadius.md),
                          border: Border.all(
                            color: theme.colorScheme.error.withValues(
                              alpha: 0.28,
                            ),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  Icons.warning_amber_rounded,
                                  color: theme.colorScheme.error,
                                  size: 20,
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  'Important',
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    color: theme.colorScheme.onErrorContainer,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'If you forget this password, your data cannot be recovered. '
                              'There is no reset, no backup, and no way to regain access. '
                              'Write it down and store it in a safe place.',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onErrorContainer,
                                height: 1.4,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Material(
                              type: MaterialType.transparency,
                              child: CheckboxListTile(
                                value: _warningAcknowledged,
                                onChanged: (v) => setState(
                                  () => _warningAcknowledged = v ?? false,
                                ),
                                title: Text(
                                  'I understand: a forgotten password means permanent data loss.',
                                  style: TextStyle(
                                    color: theme.colorScheme.onErrorContainer,
                                    fontSize: 12.5,
                                  ),
                                ),
                                controlAffinity:
                                    ListTileControlAffinity.leading,
                                contentPadding: EdgeInsets.zero,
                                dense: true,
                              ),
                            ),
                          ],
                        ),
                      ),

                      const SizedBox(height: 20),

                      // ── Password field ────────────────────────────────────────────────
                      TextField(
                        controller: _passwordController,
                        obscureText: _obscurePassword,
                        textInputAction: TextInputAction.next,
                        onChanged: _onPasswordChanged,
                        decoration: authFieldDecoration(
                          label: 'Master password',
                          obscure: _obscurePassword,
                          onToggleObscure: () => setState(
                            () => _obscurePassword = !_obscurePassword,
                          ),
                        ),
                      ),

                      if (_strengthScore >= 0) ...[
                        const SizedBox(height: 8),
                        _StrengthIndicator(score: _strengthScore),
                        if (_strengthCrackTime != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            'Estimated crack time: $_strengthCrackTime',
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                        if (_strengthFeedback != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            _strengthFeedback!,
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ],

                      const SizedBox(height: 14),

                      // ── Confirm field ─────────────────────────────────────────────────
                      TextField(
                        controller: _confirmController,
                        obscureText: _obscureConfirm,
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) {
                          if (!isLoading) _createVault();
                        },
                        decoration: authFieldDecoration(
                          label: 'Confirm master password',
                          obscure: _obscureConfirm,
                          onToggleObscure: () => setState(
                            () => _obscureConfirm = !_obscureConfirm,
                          ),
                        ),
                      ),

                      if (_errorMessage != null) ...[
                        const SizedBox(height: 12),
                        Text(
                          _errorMessage!,
                          style: TextStyle(color: theme.colorScheme.error),
                        ),
                      ],

                      const SizedBox(height: 24),

                      FilledButton(
                        onPressed: isLoading ? null : _createVault,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(double.infinity, 50),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(AppRadius.lg),
                          ),
                        ),
                        child: isLoading
                            ? const Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  FilledButtonSpinner(),
                                  SizedBox(width: 12),
                                  Text('Creating vault…'),
                                ],
                              )
                            : const Text(
                                'Create Vault',
                                style: TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _StrengthIndicator extends StatelessWidget {
  final int score;
  const _StrengthIndicator({required this.score});

  @override
  Widget build(BuildContext context) {
    final labels = ['Very weak', 'Weak', 'Fair', 'Strong', 'Very strong'];
    final colors = AppColors.strength;
    final idx = score.clamp(0, 4);
    return Row(
      children: [
        Expanded(
          child: LinearProgressIndicator(
            value: (idx + 1) / 5,
            color: colors[idx],
            backgroundColor: AppColors.track,
          ),
        ),
        const SizedBox(width: 8),
        Text(labels[idx], style: TextStyle(fontSize: 12, color: colors[idx])),
      ],
    );
  }
}
