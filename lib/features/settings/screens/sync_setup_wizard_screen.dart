import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/constants/settings_store.dart';
import '../../../services/sync/sync_crypto.dart';
import '../../../services/sync/sync_engine.dart';
import '../../../widgets/ambient_auth_backdrop.dart';
import '../../../widgets/desktop_title_bar.dart';
import '../../../widgets/filled_button_spinner.dart';
import '../providers/settings_provider.dart';
import '../widgets/export_account_recovery_dialog.dart';
import '../widgets/settings_frosted_widgets.dart';
import 'sync_settings_screen.dart';
import '../../../app/tokens.dart';
import '../../../core/utils/platform_ui.dart';
import '../../../widgets/app_toast.dart';

/// Interactive setup wizard for connecting the local vault to the sync backend.
///
/// Features a centered, justified layout that aligns with the app's frosted-glass
/// design language. By default the app remains 100% offline; completing this
/// wizard activates end-to-end encrypted backup and sync.
class SyncSetupWizardScreen extends ConsumerStatefulWidget {
  final bool isReconfiguring;

  const SyncSetupWizardScreen({super.key, this.isReconfiguring = false});

  @override
  ConsumerState<SyncSetupWizardScreen> createState() =>
      _SyncSetupWizardScreenState();
}

class _SyncSetupWizardScreenState extends ConsumerState<SyncSetupWizardScreen> {
  bool _isSaving = false;

  /// Sync is on: the wizard now offers the two steps that keep the vault
  /// safe and shared (a recovery file, another device).
  bool _done = false;

  Future<void> _completeSetup() async {
    if (_isSaving) return;
    setState(() => _isSaving = true);

    try {
      // Save preferences with configured sync server.
      ref.read(syncServerUrlProvider.notifier).state =
          SettingsStore.syncServerUrl;
      ref.read(syncEnabledProvider.notifier).state = true;

      // Initialize device keys and await initial registration/sync so the
      // device is immediately ready to pair other devices once the wizard closes.
      await SyncCrypto.instance.init();
      await SyncEngine.instance.triggerSync(silent: false);

      if (!mounted) return;
      final state = SyncEngine.instance.currentState;
      final syncFailed = state == SyncState.error || state == SyncState.offline;
      setState(() => _isSaving = false);
      AppToast.snack(
        context,
        SnackBar(
          content: Row(
            children: [
              Icon(
                syncFailed
                    ? Icons.cloud_off_rounded
                    : Icons.check_circle_outline,
                color: syncFailed ? AppColors.warningStrong : AppColors.success,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  syncFailed
                      ? 'Backup & Sync enabled. Initial sync will retry when online.'
                      : widget.isReconfiguring
                      ? 'Sync configuration updated.'
                      : 'Backup & Sync successfully enabled!',
                ),
              ),
            ],
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
      if (widget.isReconfiguring) {
        Navigator.of(context).pop(true);
      } else {
        setState(() => _done = true);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSaving = false);
      AppToast.snack(
        context,
        SnackBar(
          content: Text('Could not enable sync: $e'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isMacOS = isMacOSUi;
    final primaryBlack = isDark ? Colors.white : const Color(0xFF111114);
    final title = widget.isReconfiguring
        ? 'Sync Server Configuration'
        : 'Backup & Sync Wizard';

    return Scaffold(
      backgroundColor: isDark ? AppPalette.canvasDark : AppPalette.canvasLight,
      extendBodyBehindAppBar: true,
      appBar: isMacOS
          ? DesktopTitleBar(title: title, transparent: true)
          : buildFrostedAppBar(context: context, title: title),
      body: Stack(
        fit: StackFit.expand,
        children: [
          AmbientAuthBackdrop(isDark: isDark),
          SafeArea(
            top: isMacOS,
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                20,
                isMacOS ? 20 : floatingHeaderTopOffset(context),
                20,
                32,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 500),
                  child: FrostedAuthCard(
                    maxWidth: 500,
                    padding: const EdgeInsets.fromLTRB(24, 28, 24, 24),
                    child: _done
                        ? _buildNextSteps(context, primaryBlack)
                        : Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Center(
                                child: Container(
                                  width: 72,
                                  height: 72,
                                  decoration: BoxDecoration(
                                    color:
                                        (isDark
                                                ? Colors.white
                                                : theme.colorScheme.primary)
                                            .withValues(alpha: 0.10),
                                    borderRadius: BorderRadius.circular(
                                      AppRadius.lg,
                                    ),
                                    border: Border.all(
                                      color:
                                          (isDark
                                                  ? Colors.white
                                                  : theme.colorScheme.primary)
                                              .withValues(alpha: 0.16),
                                      width: 1.5,
                                    ),
                                  ),
                                  child: Center(
                                    child: Icon(
                                      Icons.cloud_sync_rounded,
                                      size: 38,
                                      color: isDark
                                          ? Colors.white
                                          : theme.colorScheme.primary,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 16),
                              Text(
                                widget.isReconfiguring
                                    ? 'NexxPass Cloud Sync'
                                    : 'Set Up Backup & Sync',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.bold,
                                  color: primaryBlack,
                                  letterSpacing: -0.2,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                ),
                                child: Text(
                                  'Initializes end-to-end encrypted backup and synchronization. Your vault data remains 100% encrypted on your device.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    color: primaryBlack.withValues(alpha: 0.68),
                                    height: 1.4,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 22),
                              const SettingsSectionHeader(
                                title: 'NEW SYNC SETUP',
                              ),
                              FrostedSettingsCard(
                                margin: EdgeInsets.zero,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 8,
                                ),
                                child: const ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  leading: SettingsIconBadge(
                                    icon: Icons.shield_outlined,
                                  ),
                                  title: Text(
                                    'Primary Device Setup',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w600,
                                      fontSize: 14.5,
                                    ),
                                  ),
                                  subtitle: Text(
                                    'Initializes end-to-end encrypted cloud backup for this device using your local master credentials.',
                                    style: TextStyle(fontSize: 12),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 24),
                              FilledButton(
                                style: FilledButton.styleFrom(
                                  minimumSize: const Size(double.infinity, 50),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(
                                      AppRadius.lg,
                                    ),
                                  ),
                                ),
                                onPressed: _isSaving ? null : _completeSetup,
                                child: _isSaving
                                    ? const Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          FilledButtonSpinner(size: 18),
                                          SizedBox(width: 10),
                                          Text('Enabling Sync…'),
                                        ],
                                      )
                                    : Text(
                                        widget.isReconfiguring
                                            ? 'Save Sync Configuration'
                                            : 'Enable Backup & Sync',
                                        style: const TextStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                              ),
                              const SizedBox(height: 10),
                              TextButton(
                                style: TextButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 12,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(
                                      AppRadius.lg,
                                    ),
                                  ),
                                ),
                                onPressed: _isSaving
                                    ? null
                                    : () => Navigator.of(context).pop(false),
                                child: Text(
                                  widget.isReconfiguring
                                      ? 'Close'
                                      : 'Cancel (Keep Local Only)',
                                  style: TextStyle(
                                    color: primaryBlack.withValues(alpha: 0.65),
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                            ],
                          ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _saveRecoveryFile() async {
    await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const ExportAccountRecoveryDialog(),
    );
    if (mounted) setState(() {});
  }

  /// Opens Sync settings straight onto "Add device"; the wizard's caller
  /// still hears that sync was turned on.
  void _addDevice() {
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => const SyncSettingsScreen(openAddDevice: true),
      ),
      result: true,
    );
  }

  Widget _buildNextSteps(BuildContext context, Color primaryBlack) {
    final theme = Theme.of(context);
    final saved = SettingsStore.recoveryFileSavedAt != null;
    final tileTitle = const TextStyle(
      fontWeight: FontWeight.w600,
      fontSize: 14.5,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Icon(
          Icons.check_circle_rounded,
          size: 48,
          color: theme.colorScheme.primary,
        ),
        const SizedBox(height: 12),
        Text(
          'Sync is on',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.bold,
            color: primaryBlack,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'Two more steps keep this vault safe and on your other devices.',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 13.5,
            color: primaryBlack.withValues(alpha: 0.68),
            height: 1.4,
          ),
        ),
        const SizedBox(height: 20),
        FrostedSettingsCard(
          margin: EdgeInsets.zero,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Column(
            children: [
              ListTile(
                key: const Key('sync_next_recovery'),
                contentPadding: EdgeInsets.zero,
                leading: const SettingsIconBadge(icon: Icons.shield_outlined),
                title: Text('Save a recovery file', style: tileTitle),
                subtitle: const Text(
                  'With your master password, it brings your vault back if '
                  'you lose every device.',
                  style: TextStyle(fontSize: 12),
                ),
                trailing: saved
                    ? Icon(
                        Icons.check_circle_rounded,
                        color: theme.colorScheme.primary,
                      )
                    : FilledButton.tonal(
                        onPressed: _saveRecoveryFile,
                        child: const Text('Save…'),
                      ),
              ),
              const Divider(height: 1, indent: 52),
              ListTile(
                key: const Key('sync_next_add_device'),
                contentPadding: EdgeInsets.zero,
                leading: const SettingsIconBadge(icon: Icons.devices_rounded),
                title: Text('Add another device', style: tileTitle),
                subtitle: const Text(
                  'Show a code to scan with NexxPass on your phone or '
                  'computer.',
                  style: TextStyle(fontSize: 12),
                ),
                trailing: FilledButton.tonal(
                  onPressed: _addDevice,
                  child: const Text('Add…'),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        FilledButton(
          key: const Key('sync_next_done'),
          style: FilledButton.styleFrom(
            minimumSize: const Size(double.infinity, 50),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.lg),
            ),
          ),
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Done'),
        ),
      ],
    );
  }
}
