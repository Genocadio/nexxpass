import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/errors/vault_errors.dart';
import '../../../core/utils/platform_ui.dart';
import '../../../services/vault_service.dart';
import '../../../widgets/app_toast.dart';
import '../../biometric/biometric_unlock_service.dart';
import '../../biometric/providers/biometric_providers.dart';
import '../../settings/providers/settings_provider.dart';
import '../../settings/screens/sync_setup_wizard_screen.dart';
import '../../settings/widgets/import_data_dialog.dart';
import '../../settings/widgets/master_password_reentry_dialog.dart';
import '../../settings/widgets/settings_frosted_widgets.dart';
import '../setup_password_hold.dart';

/// The step after creating a vault: the few things worth doing first, each
/// optional and each also in Settings. Quick unlock uses the password just
/// typed (from [SetupPasswordHold]) so it needs no second typing; those
/// bytes are zeroed as soon as they are used, another item is opened, or
/// this step closes.
class QuickSetupScreen extends ConsumerStatefulWidget {
  const QuickSetupScreen({super.key});

  @override
  ConsumerState<QuickSetupScreen> createState() => _QuickSetupScreenState();
}

class _QuickSetupScreenState extends ConsumerState<QuickSetupScreen> {
  Uint8List? _password;
  bool _enrolling = false;

  @override
  void initState() {
    super.initState();
    _password = SetupPasswordHold.take();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) refreshBiometricState(ref);
    });
  }

  @override
  void dispose() {
    _dropPassword();
    super.dispose();
  }

  /// Zeroes the held password; quick unlock then asks for it again.
  void _dropPassword() {
    final bytes = _password;
    _password = null;
    bytes?.fillRange(0, bytes.length, 0);
  }

  void _snack(String message) =>
      AppToast.snack(context, SnackBar(content: Text(message)));

  Future<void> _turnOnQuickUnlock() async {
    setState(() => _enrolling = true);
    try {
      final held = _password;
      List<int>? slotSecret;
      if (held != null) {
        try {
          slotSecret = await VaultService.instance.enrollBiometricSlot(held);
        } finally {
          _dropPassword();
        }
      } else {
        slotSecret = await showDialog<List<int>>(
          context: context,
          barrierDismissible: false,
          builder: (_) => MasterPasswordReentryDialog(
            subtitle: 'Enter your master password to set up quick unlock.',
            verify: (password) async {
              final bytes = encodeMasterPassword(password);
              try {
                return await VaultService.instance.enrollBiometricSlot(bytes);
              } finally {
                bytes.fillRange(0, bytes.length, 0);
              }
            },
          ),
        );
      }
      if (slotSecret == null) return;
      if (!mounted) {
        slotSecret.fillRange(0, slotSecret.length, 0);
        return;
      }
      await enrollQuickUnlock(ref, slotSecret);
      if (mounted) await refreshBiometricState(ref);
    } on BiometricException catch (e) {
      if (mounted) _snack(e.message);
    } on VaultError catch (e) {
      if (mounted) _snack(e.userMessage);
    } catch (_) {
      if (mounted) _snack('Quick unlock setup failed.');
    } finally {
      if (mounted) setState(() => _enrolling = false);
    }
  }

  /// Opens another item. The held password is dropped first: it is only
  /// for turning on quick unlock right here.
  Future<void> _open(Future<void> Function() action) async {
    _dropPassword();
    await action();
  }

  Future<void> _setUpSync() async {
    final done = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const SyncSetupWizardScreen()),
    );
    if (done == true && mounted) {
      ref.read(syncEnabledProvider.notifier).state = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isMac = isMacOSUi;
    final android = defaultTargetPlatform == TargetPlatform.android;
    final canQuickUnlock =
        ref.watch(biometricUnlockAvailableProvider) &&
        ref.watch(biometricAvailableProvider);
    final quickUnlockOn = ref.watch(biometricEnrolledProvider);
    final syncOn = ref.watch(syncEnabledProvider);
    final systemAutofill = ref.watch(systemAutofillAvailableProvider);
    // Android and a team-signed Mac fill through the system; otherwise the
    // browser extension is how filling starts.
    final autofillRoute = android || (isMac && systemAutofill)
        ? '/autofill'
        : '/browser-extension';

    Widget item({
      required Key key,
      required IconData icon,
      required String title,
      required String subtitle,
      required bool done,
      required String action,
      required VoidCallback? onPressed,
    }) {
      return ListTile(
        key: key,
        contentPadding: EdgeInsets.zero,
        leading: SettingsIconBadge(icon: icon),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(subtitle),
        trailing: done
            ? Icon(Icons.check_circle_rounded, color: theme.colorScheme.primary)
            : FilledButton.tonal(onPressed: onPressed, child: Text(action)),
      );
    }

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(
              children: [
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(20, 32, 20, 16),
                    children: [
                      Text(
                        'Your vault is ready',
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'A few optional steps. Each one is also in Settings.',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 20),
                      FrostedSettingsCard(
                        child: Column(
                          children: [
                            if (canQuickUnlock) ...[
                              item(
                                key: const Key('quick_setup_unlock'),
                                icon: Icons.fingerprint_rounded,
                                title: isMac
                                    ? 'Unlock with Touch ID'
                                    : 'Unlock with your fingerprint or face',
                                subtitle:
                                    'No need to type your master password '
                                    'every time',
                                done: quickUnlockOn,
                                action: _enrolling ? 'Turning on…' : 'Turn on',
                                onPressed: _enrolling
                                    ? null
                                    : _turnOnQuickUnlock,
                              ),
                              const Divider(height: 1, indent: 52),
                            ],
                            item(
                              key: const Key('quick_setup_autofill'),
                              icon: Icons.password_rounded,
                              title: autofillRoute == '/autofill'
                                  ? 'Fill passwords in apps and browsers'
                                  : 'Fill passwords in your browser',
                              subtitle: autofillRoute == '/autofill'
                                  ? 'Choose NexxPass as the autofill service'
                                  : 'Add the NexxPass browser extension',
                              done: false,
                              action: 'Set up',
                              onPressed: () =>
                                  _open(() => context.push(autofillRoute)),
                            ),
                            const Divider(height: 1, indent: 52),
                            item(
                              key: const Key('quick_setup_import'),
                              icon: Icons.download_rounded,
                              title: 'Import passwords',
                              subtitle:
                                  'From Chrome, 1Password, Bitwarden or a CSV '
                                  'file',
                              done: false,
                              action: 'Import',
                              onPressed: () => _open(
                                () => showDialog<void>(
                                  context: context,
                                  builder: (_) => const ImportDataDialog(),
                                ),
                              ),
                            ),
                            const Divider(height: 1, indent: 52),
                            item(
                              key: const Key('quick_setup_sync'),
                              icon: Icons.sync_rounded,
                              title: 'Sync with your other devices',
                              subtitle:
                                  'Optional: without it, your vault stays on '
                                  'this device only',
                              done: syncOn,
                              action: 'Set up',
                              onPressed: () => _open(_setUpSync),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                // Always in view, however long the list.
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      key: const Key('quick_setup_done'),
                      onPressed: () => context.go('/vault'),
                      child: const Text('Go to vault'),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
