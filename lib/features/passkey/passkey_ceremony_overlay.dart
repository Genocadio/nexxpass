import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../authentication/providers/auth_provider.dart';
import '../biometric/providers/biometric_providers.dart';
import '../../widgets/filled_button_spinner.dart';
import 'passkey_ceremony.dart';

/// Full-screen overlay that renders the in-flight passkey ceremony.
///
/// Sits above the router inside [NexxPassApp] and is visible only while the
/// ceremony is active. Renders one of four cards over a dimmed barrier:
///
///  - **needsUnlock** — master-password field plus a biometric button when
///    the device has one enrolled. The ceremony cannot proceed until the
///    vault is open, so this card is blocking (the barrier ignores taps
///    outside; Cancel is the only way out).
///  - **chooseTarget** — the attach picker: file the new passkey on a login
///    the vault already holds for this site, or mint a standalone entry.
///    Also blocking.
///  - **verifying / working** — a progress card while the biometric prompt
///    or the Rust core is running. Also blocking.
///  - **done** — a brief success tick; auto-dismisses.
///  - **error** — the failure message with a dismiss button. The ceremony
///    has already been cancelled on the Kotlin side by the time this shows.
///
/// The overlay is a plain `ConsumerWidget` that watches the ceremony
/// controller via an [AnimatedBuilder]: the controller is a [ChangeNotifier]
/// singleton, not a Riverpod provider, because the channel handler must reach
/// it before (and independently of) the widget tree.
class PasskeyCeremonyOverlay extends ConsumerWidget {
  const PasskeyCeremonyOverlay({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = PasskeyCeremonyController.instance;
    ref.listen<bool>(isUnlockedProvider, (prev, next) {
      if (next) {
        unawaited(controller.onExternalVaultUnlocked());
      }
    });
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final state = controller.state;
        if (!state.isActive) return const SizedBox.shrink();

        final rpLabel = state.rpName ?? state.rpId ?? 'the app';

        return Stack(
          children: [
            // Dimmed barrier. Dismissible only when the ceremony is not
            // mid-operation — tapping away during a Rust call would leave
            // the relying party hanging until its timeout.
            ModalBarrier(
              dismissible: state.status == PasskeyCeremonyStatus.error ||
                  state.status == PasskeyCeremonyStatus.done,
              color: Colors.black54,
              onDismiss: () => controller.cancel(),
            ),
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Card(
                    elevation: 8,
                    clipBehavior: Clip.antiAlias,
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: switch (state.status) {
                        PasskeyCeremonyStatus.needsUnlock => _UnlockCard(
                          controller: controller,
                          rpLabel: rpLabel,
                          userName: state.userName,
                        ),
                        PasskeyCeremonyStatus.chooseTarget => _AttachCard(
                          controller: controller,
                          rpLabel: rpLabel,
                          candidates: state.attachCandidates,
                        ),
                        PasskeyCeremonyStatus.verifying =>
                          _ProgressCard(
                            title: 'Verify it\'s you',
                            subtitle: 'Confirm it\'s you to continue with '
                                '$rpLabel.',
                          ),
                        PasskeyCeremonyStatus.working => _ProgressCard(
                          title: state.flow == 'create'
                              ? 'Creating passkey'
                              : state.flow == 'unlock_relay'
                              ? 'Finding your passkeys'
                              : 'Signing in',
                          subtitle: state.flow == 'unlock_relay'
                              ? 'Searching your vault for $rpLabel…'
                              : 'Continuing with $rpLabel…',
                        ),
                        PasskeyCeremonyStatus.done => _DoneCard(
                          rpLabel: rpLabel,
                        ),
                        PasskeyCeremonyStatus.error => _ErrorCard(
                          controller: controller,
                          message: state.errorMessage ??
                              'The passkey request could not be completed.',
                        ),
                        PasskeyCeremonyStatus.idle =>
                          const SizedBox.shrink(),
                      },
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Blocking unlock form: master password plus an optional biometric button.
class _UnlockCard extends ConsumerStatefulWidget {
  const _UnlockCard({
    required this.controller,
    required this.rpLabel,
    required this.userName,
  });

  final PasskeyCeremonyController controller;
  final String rpLabel;
  final String? userName;

  @override
  ConsumerState<_UnlockCard> createState() => _UnlockCardState();
}

class _UnlockCardState extends ConsumerState<_UnlockCard> {
  final _passwordController = TextEditingController();
  bool _submitting = false;

  @override
  void dispose() {
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    setState(() => _submitting = true);
    try {
      await widget.controller.submitPassword(_passwordController.text);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _biometric() async {
    if (_submitting) return;
    setState(() => _submitting = true);
    try {
      await widget.controller.submitBiometric();
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final biometricEnrolled = ref.watch(biometricEnrolledProvider);
    final biometricAvailable = ref.watch(biometricAvailableProvider);
    final canBiometric = biometricEnrolled && biometricAvailable;

    final errorText = widget.controller.state.errorMessage;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Icon(
          Icons.key,
          size: 40,
          color: theme.colorScheme.primary,
        ),
        const SizedBox(height: 16),
        Text(
          'Unlock NexxPass',
          style: theme.textTheme.titleLarge,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 8),
        Text(
          widget.userName != null && widget.userName!.isNotEmpty
              ? 'Sign in as ${widget.userName} on ${widget.rpLabel}'
              : 'Continue to ${widget.rpLabel}',
          style: theme.textTheme.bodyMedium,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 24),
        TextField(
          controller: _passwordController,
          autofocus: true,
          obscureText: true,
          enabled: !_submitting,
          textInputAction: TextInputAction.go,
          decoration: InputDecoration(
            labelText: 'Master password',
            errorText: errorText,
            border: const OutlineInputBorder(),
          ),
          onSubmitted: (_) => _submit(),
        ),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: _submitting ? null : _submit,
          child: _submitting
              ? const FilledButtonSpinner()
              : const Text('Unlock'),
        ),
        if (canBiometric) ...[
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _submitting ? null : _biometric,
            icon: const Icon(Icons.fingerprint),
            label: const Text('Use biometrics'),
          ),
        ],
        const SizedBox(height: 8),
        TextButton(
          onPressed: _submitting
              ? null
              : () => widget.controller.cancel(),
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}

/// Attach chooser shown when the vault already holds logins for this site:
/// file the new credential on one of them, or mint a standalone entry.
/// Blocking — the relying party is waiting for the registration answer.
class _AttachCard extends StatelessWidget {
  const _AttachCard({
    required this.controller,
    required this.rpLabel,
    required this.candidates,
  });

  final PasskeyCeremonyController controller;
  final String rpLabel;
  final List<PasskeyAttachCandidate> candidates;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Icon(Icons.key, size: 40, color: theme.colorScheme.primary),
        const SizedBox(height: 16),
        Text(
          'Save passkey for',
          style: theme.textTheme.titleLarge,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 4),
        Text(
          rpLabel,
          style: theme.textTheme.bodyLarge,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 8),
        Text(
          'Add it to an existing entry, or keep it as its own record.',
          style: theme.textTheme.bodyMedium,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 16),
        Flexible(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final c in candidates)
                  Card(
                    margin: const EdgeInsets.symmetric(vertical: 4),
                    child: ListTile(
                      leading: const Icon(Icons.login),
                      title: Text(c.title),
                      subtitle: c.username.isEmpty ? null : Text(c.username),
                      onTap: () => controller.chooseTarget(c.uuid),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: () => controller.chooseTarget(null),
          icon: const Icon(Icons.add),
          label: const Text('New standalone entry'),
        ),
        const SizedBox(height: 4),
        TextButton(
          onPressed: () => controller.cancel(),
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}

/// Spinner + caption shown while a biometric prompt or the Rust core is
/// running. No way out except the system back gesture delivering a cancel —
/// an in-flight ceremony must not be abandoned halfway.
class _ProgressCard extends StatelessWidget {
  const _ProgressCard({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(
          height: 40,
          width: 40,
          child: CircularProgressIndicator(),
        ),
        const SizedBox(height: 24),
        Text(title, style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        Text(
          subtitle,
          style: theme.textTheme.bodyMedium,
          textAlign: TextAlign.center,
        ),
      ],
    );
  }
}

/// Brief success tick shown before the overlay auto-dismisses.
class _DoneCard extends StatelessWidget {
  const _DoneCard({required this.rpLabel});

  final String rpLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.check_circle, size: 48, color: theme.colorScheme.primary),
        const SizedBox(height: 16),
        Text('Done', style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        Text(
          'Continuing with $rpLabel…',
          style: theme.textTheme.bodyMedium,
          textAlign: TextAlign.center,
        ),
      ],
    );
  }
}

/// Failure card. The ceremony has already been cancelled on the Kotlin side
/// (the relying party saw a clean cancel); this card only tells the user
/// what went wrong.
class _ErrorCard extends StatelessWidget {
  const _ErrorCard({required this.controller, required this.message});

  final PasskeyCeremonyController controller;
  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.error_outline, size: 40, color: theme.colorScheme.error),
        const SizedBox(height: 16),
        Text(
          'Passkey request cancelled',
          style: theme.textTheme.titleMedium,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 8),
        Text(
          message,
          style: theme.textTheme.bodyMedium,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 24),
        FilledButton(
          onPressed: controller.dismissError,
          child: const Text('OK'),
        ),
      ],
    );
  }
}
