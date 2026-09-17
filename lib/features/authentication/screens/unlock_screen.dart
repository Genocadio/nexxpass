import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../services/vault_service.dart';
import '../../../core/errors/vault_errors.dart';
import '../providers/auth_provider.dart';
import '../../vault/providers/vault_provider.dart';

class UnlockScreen extends ConsumerStatefulWidget {
  const UnlockScreen({super.key});

  @override
  ConsumerState<UnlockScreen> createState() => _UnlockScreenState();
}

class _UnlockScreenState extends ConsumerState<UnlockScreen> {
  final _passwordController = TextEditingController();
  bool _obscurePassword = true;
  String? _errorMessage;

  @override
  void dispose() {
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _unlock() async {
    final password = _passwordController.text;
    if (password.isEmpty) {
      setState(() => _errorMessage = 'Please enter your master password.');
      return;
    }

    ref.read(authLoadingProvider.notifier).state = true;
    setState(() => _errorMessage = null);

    try {
      final passwordBytes = Uint8List.fromList(password.codeUnits);
      await VaultService.instance.unlockVault(passwordBytes);
      // passwordBytes zeroed inside unlockVault.

      if (!mounted) return;
      ref.read(isUnlockedProvider.notifier).state = true;

      // Load records into memory.
      final records = await VaultService.instance.listRecords();
      if (!mounted) return;
      ref.read(recordsProvider.notifier).state = records;
      context.go('/vault');
    } on InvalidMasterPasswordError {
      // Generic message — no hint about which check failed.
      setState(() => _errorMessage = 'Incorrect password. Please try again.');
    } on VaultIntegrityError catch (e) {
      setState(() => _errorMessage = e.userMessage);
    } on VaultError catch (e) {
      setState(() => _errorMessage = e.userMessage);
    } finally {
      ref.read(authLoadingProvider.notifier).state = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isLoading = ref.watch(authLoadingProvider);

    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 48),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.lock_outline,
                size: 64,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(height: 24),
              Text('NexxPass', style: theme.textTheme.headlineMedium),
              const SizedBox(height: 8),
              Text(
                'Enter your master password to unlock your vault.',
                style: theme.textTheme.bodyLarge,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 40),
              TextField(
                controller: _passwordController,
                obscureText: _obscurePassword,
                autofocus: true,
                onSubmitted: (_) => _unlock(),
                decoration: InputDecoration(
                  labelText: 'Master password',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    icon: Icon(_obscurePassword
                        ? Icons.visibility_off
                        : Icons.visibility),
                    onPressed: () =>
                        setState(() => _obscurePassword = !_obscurePassword),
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
              const SizedBox(height: 24),
              FilledButton(
                onPressed: isLoading ? null : _unlock,
                style: FilledButton.styleFrom(
                  minimumSize: const Size(double.infinity, 52),
                ),
                child: isLoading
                    ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Unlock'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
