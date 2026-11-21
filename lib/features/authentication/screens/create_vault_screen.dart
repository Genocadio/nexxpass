import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../services/vault_service.dart';
import '../../../app/tokens.dart';
import '../../../core/errors/vault_errors.dart';
import '../../../widgets/filled_button_spinner.dart';
import '../../../widgets/app_logo.dart';
import '../../../widgets/floating_pill_header.dart';
import '../../../widgets/desktop_auth_card.dart';
import '../../../widgets/desktop_title_bar.dart';
import '../../vault/providers/vault_provider.dart';
import '../providers/auth_provider.dart';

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
        context.go('/vault');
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
    final isLoading = ref.watch(authLoadingProvider);

    final isMacOS = !kIsWeb && Platform.isMacOS;

    return Scaffold(
      extendBodyBehindAppBar: !isMacOS,
      appBar: isMacOS
          ? const DesktopTitleBar(title: 'Create Vault')
          : const FloatingPillAppBar(title: 'Create Vault'),
      body: SafeArea(
        top: isMacOS,
        child: DesktopAuthCard(
          maxWidth: 480,
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
          child: SingleChildScrollView(
            padding: isMacOS
                ? EdgeInsets.zero
                : EdgeInsets.fromLTRB(
                    16,
                    floatingHeaderTopOffset(context),
                    16,
                    24,
                  ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Padding(
                    padding: EdgeInsets.only(
                      top: (!kIsWeb && Platform.isMacOS) ? 0 : 8,
                      bottom: (!kIsWeb && Platform.isMacOS) ? 14 : 20,
                    ),
                    child: AppLogo(size: (!kIsWeb && Platform.isMacOS) ? 52 : 64),
                  ),
                ),
                Text('Choose a master password', style: theme.textTheme.titleLarge),
                const SizedBox(height: 8),
                Text(
                  'This password protects your entire vault. Choose something strong and memorable.',
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 24),

            // ── Warning ──────────────────────────────────────────────────────
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: theme.colorScheme.errorContainer,
                borderRadius: AppRadius.radiusXl,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        color: theme.colorScheme.error,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'Important',
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: theme.colorScheme.onErrorContainer,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'If you forget this password, your data cannot be recovered. '
                    'There is no reset, no backup, and no way to regain access. '
                    'Write it down and store it in a safe place.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onErrorContainer,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Material(
                    type: MaterialType.transparency,
                    child: CheckboxListTile(
                      value: _warningAcknowledged,
                      onChanged: (v) =>
                          setState(() => _warningAcknowledged = v ?? false),
                      title: Text(
                        'I understand: a forgotten password means permanent data loss.',
                        style: TextStyle(
                          color: theme.colorScheme.onErrorContainer,
                          fontSize: 13,
                        ),
                      ),
                      controlAffinity: ListTileControlAffinity.leading,
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 24),

            // ── Password field ────────────────────────────────────────────────
            TextField(
              controller: _passwordController,
              obscureText: _obscurePassword,
              onChanged: _onPasswordChanged,
              decoration: InputDecoration(
                labelText: 'Master password',
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscurePassword ? Icons.visibility_off : Icons.visibility,
                  ),
                  onPressed: () =>
                      setState(() => _obscurePassword = !_obscurePassword),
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
                Text(_strengthFeedback!, style: theme.textTheme.bodySmall),
              ],
            ],

            const SizedBox(height: 16),

            // ── Confirm field ─────────────────────────────────────────────────
            TextField(
              controller: _confirmController,
              obscureText: _obscureConfirm,
              decoration: InputDecoration(
                labelText: 'Confirm master password',
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscureConfirm ? Icons.visibility_off : Icons.visibility,
                  ),
                  onPressed: () =>
                      setState(() => _obscureConfirm = !_obscureConfirm),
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

            const SizedBox(height: 32),

            FilledButton(
              onPressed: isLoading ? null : _createVault,
              style: FilledButton.styleFrom(
                minimumSize: const Size(double.infinity, 52),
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
                  : const Text('Create Vault'),
            ),
          ],
        ),
      ),
    ),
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
