import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexxpass/features/authentication/screens/create_vault_screen.dart';
import 'package:nexxpass/features/authentication/screens/unlock_screen.dart';
import 'package:nexxpass/features/autofill/screens/autofill_settings_screen.dart';
import 'package:nexxpass/features/onboarding/screens/onboarding_screen.dart';
import 'package:nexxpass/features/password_generator/screens/password_generator_screen.dart';
import 'package:nexxpass/features/password_health/screens/password_health_screen.dart';
import 'package:nexxpass/features/settings/screens/settings_screen.dart';
import 'package:nexxpass/features/vault/screens/record_detail_screen.dart';
import 'package:nexxpass/features/vault/screens/record_edit_screen.dart';
import 'package:nexxpass/features/vault/screens/trash_screen.dart';
import 'package:nexxpass/features/vault/screens/vault_home_screen.dart';
import 'package:nexxpass/widgets/app_toast.dart';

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
