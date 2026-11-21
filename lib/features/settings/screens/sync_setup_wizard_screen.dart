import 'dart:async';
import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/settings_store.dart';
import '../../../services/sync/sync_crypto.dart';
import '../../../services/sync/sync_engine.dart';
import '../../../widgets/filled_button_spinner.dart';
import '../providers/settings_provider.dart';
import '../widgets/settings_frosted_widgets.dart';

/// Interactive setup wizard for connecting the local vault to the sync backend.
///
/// Features a centered, justified layout that aligns with the app's frosted-glass
/// design language. By default the app remains 100% offline; completing this
/// wizard activates end-to-end encrypted backup and sync.
class SyncSetupWizardScreen extends ConsumerStatefulWidget {
  final bool isReconfiguring;

  const SyncSetupWizardScreen({
    super.key,
    this.isReconfiguring = false,
  });

  @override
  ConsumerState<SyncSetupWizardScreen> createState() =>
      _SyncSetupWizardScreenState();
}

class _SyncSetupWizardScreenState
    extends ConsumerState<SyncSetupWizardScreen> {
  final TextEditingController _deviceNameController = TextEditingController();
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _deviceNameController.text =
        Platform.isAndroid ? 'Android Phone' : 'Mobile Device';
  }

  @override
  void dispose() {
    _deviceNameController.dispose();
    super.dispose();
  }

  Future<void> _completeSetup() async {
    setState(() => _isSaving = true);

    // Save preferences with hardwired sync server
    ref.read(syncServerUrlProvider.notifier).state = SettingsStore.syncServerUrl;
    ref.read(syncEnabledProvider.notifier).state = true;
    SettingsStore.syncLastSyncedAt = DateTime.now().millisecondsSinceEpoch;

    // Initialize device keys and trigger background sync
    await SyncCrypto.instance.init();
    unawaited(SyncEngine.instance.triggerSync(silent: true));

    if (mounted) {
      setState(() => _isSaving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Row(
            children: [
              const Icon(Icons.check_circle_outline, color: Colors.greenAccent),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  widget.isReconfiguring
                      ? 'Sync configuration updated.'
                      : 'Backup & Sync successfully enabled!',
                ),
              ),
            ],
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
      Navigator.of(context).pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primaryBlack = isDark ? Colors.white : const Color(0xFF111114);

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: buildFrostedAppBar(
        context: context,
        title: widget.isReconfiguring
            ? 'Sync Server Configuration'
            : 'Backup & Sync Wizard',
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          return SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              20,
              floatingHeaderTopOffset(context),
              20,
              32,
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 540),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Hero Icon & Header (Justified Centered)
                    const SizedBox(height: 8),
                    Center(
                      child: Container(
                        width: 72,
                        height: 72,
                        decoration: BoxDecoration(
                          color: (isDark ? Colors.white : theme.colorScheme.primary)
                              .withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(22),
                          border: Border.all(
                            color: (isDark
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
                            color: isDark ? Colors.white : theme.colorScheme.primary,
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
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Text(
                        'Initializes end-to-end encrypted backup and synchronization. Your vault data remains 100% encrypted on your device.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 13.5,
                          color: primaryBlack.withValues(alpha: 0.65),
                          height: 1.35,
                        ),
                      ),
                    ),
                    const SizedBox(height: 24),

                    // Vault Initialization
                    const SettingsSectionHeader(title: 'NEW SYNC SETUP'),
                    FrostedSettingsCard(
                      margin: EdgeInsets.zero,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      child: Column(
                        children: [
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: const SettingsIconBadge(
                              icon: Icons.shield_outlined,
                            ),
                            title: const Text(
                              'Primary Device Setup',
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 14.5,
                              ),
                            ),
                            subtitle: const Text(
                              'Initializes end-to-end encrypted cloud backup for this device using your local master credentials.',
                              style: TextStyle(fontSize: 12),
                            ),
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 28),

                    // Justified Action Buttons
                    FilledButton(
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: _isSaving ? null : _completeSetup,
                      child: _isSaving
                          ? const FilledButtonSpinner(size: 20)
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
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: () {
                        Navigator.of(context).pop(false);
                      },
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
                    const SizedBox(height: 24),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
