import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexxpass/features/authentication/screens/create_vault_screen.dart';
import 'package:nexxpass/features/authentication/screens/unlock_screen.dart';
import 'package:nexxpass/features/autofill/screens/autofill_settings_screen.dart';
import 'package:nexxpass/features/cli_agent/cli_agent_settings_screen.dart';
import 'package:nexxpass/features/onboarding/screens/onboarding_screen.dart';
import 'package:nexxpass/features/password_generator/screens/password_generator_screen.dart';
import 'package:nexxpass/features/password_health/screens/password_health_screen.dart';
import 'package:nexxpass/features/onboarding/screens/link_account_screen.dart';
import 'package:nexxpass/features/settings/screens/settings_screen.dart';
import 'package:nexxpass/features/settings/widgets/export_vault_dialog.dart';
import 'package:nexxpass/features/settings/widgets/import_data_dialog.dart';
import 'package:nexxpass/features/ssh_agent/ssh_agent_service.dart';
import 'package:nexxpass/features/ssh_agent/ssh_agent_settings_screen.dart';
import 'package:nexxpass/features/vault/screens/record_detail_screen.dart';
import 'package:nexxpass/features/vault/screens/record_edit_screen.dart';
import 'package:nexxpass/features/vault/screens/trash_screen.dart';
import 'package:nexxpass/features/vault/screens/vault_home_screen.dart';

import 'dart:typed_data';

import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/core/rust_api.dart' as rust;
import 'package:nexxpass/widgets/app_toast.dart';
import 'package:nexxpass/features/cli_agent/nxp_installer.dart';
import 'package:nexxpass/features/settings/widgets/developer_settings_screen.dart';

import '../helpers/fake_nxp_installer.dart';

import '../helpers/vault_service_fake.dart';

class ContrastScreen {
  const ContrastScreen(this.name, this.build, {this.drive});

  final String name;
  final Widget Function(FakeVaultService fake) build;
  final Future<void> Function(WidgetTester tester, FakeVaultService fake)?
  drive;
}

Future<void> _toast(WidgetTester tester, ToastTone tone) async {
  final ctx = tester.element(find.byType(Scaffold).first);
  AppToast.show(ctx, 'Could not reach the sync server', tone: tone);
  await tester.pump(const Duration(milliseconds: 400));
}

final contrastScreens = <ContrastScreen>[
  ContrastScreen('Vault home', (_) => const VaultHomeScreen()),
  ContrastScreen(
    'Record detail',
    (f) => RecordDetailScreen(uuid: f.storedSummaries.first.uuid),
  ),
  ContrastScreen(
    'Record edit',
    (f) => RecordEditScreen(uuid: f.storedSummaries.first.uuid),
  ),
  ContrastScreen('New record', (_) => const RecordEditScreen(uuid: null)),
  ContrastScreen('Trash', (_) => const TrashScreen()),
  ContrastScreen('Password health', (_) => const PasswordHealthScreen()),
  ContrastScreen('Generator', (_) => const PasswordGeneratorScreen()),
  ContrastScreen('Settings', (_) => const SettingsScreen()),
  ContrastScreen('Security settings', (_) => const SecuritySettingsScreen()),
  ContrastScreen('Autofill settings', (_) => const AutofillSettingsScreen()),
  ContrastScreen('Preferences', (_) => const PreferencesSettingsScreen()),
  ContrastScreen('About', (_) => const AboutSettingsScreen()),
  ContrastScreen('Import/export', (_) => const ImportExportSettingsScreen()),
  ContrastScreen(
    'Browser extension',
    (_) => const BrowserExtensionSettingsScreen(),
  ),
  ContrastScreen('SSH agent', (_) {
    // Turned on, so the Terminal and Git setup blocks render too.
    SettingsStore.sshAgentEnabled = true;
    return Scaffold(
      body: SshAgentSettingsScreen(
        service: SshAgentService(core: _ContrastSshCore()),
      ),
    );
  }),
  ContrastScreen('Command line', (_) {
    // Turned on, so the install and usage blocks render too.
    SettingsStore.cliAgentEnabled = true;
    return const Scaffold(
      body: CliAgentSettingsScreen(
        nxpPath: '/Applications/NexxPass.app/nxp',
        installer: FakeNxpInstaller(NxpLinkState.absent),
      ),
    );
  }),
  ContrastScreen('Developer', (_) {
    SettingsStore.sshAgentEnabled = true;
    SettingsStore.cliAgentEnabled = true;
    return const Scaffold(body: DeveloperSettingsScreen());
  }),
  ContrastScreen('Sync settings', (_) => const SyncSettingsScreen()),
  ContrastScreen('Sync setup', (_) => const SyncSetupWizardScreen()),
  ContrastScreen(
    'Link account',
    (_) => const LinkAccountScreen(enablePolling: false),
  ),
  ContrastScreen(
    'Import dialog',
    (_) => const Scaffold(body: Center(child: ImportDataDialog())),
  ),
  // Filled in, as the user sees it before tapping Export (a disabled
  // button is exempt from the contrast minimum).
  ContrastScreen(
    'Export dialog',
    (_) => const Scaffold(body: Center(child: ExportVaultDialog())),
    drive: (t, _) async {
      for (final key in [
        'export_password_field',
        'export_confirm_password_field',
        'export_master_password_field',
      ]) {
        await t.enterText(find.byKey(Key(key)), 'correct horse');
      }
      await t.pump();
    },
  ),
  ContrastScreen('Unlock', (_) => const UnlockScreen()),
  ContrastScreen('Create vault', (_) => const CreateVaultScreen()),
  ContrastScreen('Onboarding', (_) => const OnboardingScreen()),
  for (final tone in ToastTone.values)
    ContrastScreen(
      'Toast (${tone.name})',
      (_) => const Scaffold(body: SizedBox.expand()),
      drive: (t, _) => _toast(t, tone),
    ),
];

/// Two SSH keys, one unusable, without the native library.
class _ContrastSshCore implements SshAgentCore {
  static rust.SshAgentKey _key(String title, {String problem = ''}) =>
      rust.SshAgentKey(
        recordUuid: title,
        title: title,
        algorithm: 'ssh-ed25519',
        fingerprint: 'SHA256:2bEr0GQAbXNrUBo3qPrRUGRdEj1hsIJ2Ck0R1mJXT1A',
        publicKey: 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIA $title',
        keyBlob: Uint8List.fromList(const [1, 2, 3]),
        usable: problem.isEmpty,
        problem: problem,
      );

  @override
  Future<List<rust.SshAgentKey>> listKeys() async => [
    _key('Work laptop'),
    _key('Old RSA key', problem: 'unsupported SSH key type: ssh-rsa'),
  ];

  @override
  Future<rust.SshAgentRequest> parse(Uint8List message) =>
      throw UnimplementedError();

  @override
  Future<Uint8List> identitiesAnswer(List<rust.SshAgentKey> keys) =>
      throw UnimplementedError();

  @override
  Future<Uint8List> sign(
    String recordUuid,
    Uint8List keyBlob,
    Uint8List data,
  ) => throw UnimplementedError();
}
