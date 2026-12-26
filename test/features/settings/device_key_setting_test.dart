import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexxpass/features/settings/widgets/device_key_setting.dart';
import 'package:nexxpass/services/vault_service.dart';
import 'package:nexxpass/widgets/app_switch.dart';

import '../../helpers/vault_service_fake.dart';

const _pw = 'testpassword123';

Future<FakeVaultService> _unlockedVault({bool deviceKeyOn = false}) async {
  final vault = FakeVaultService(hasVault: true)..deviceKeyOn = deviceKeyOn;
  await vault.unlockVault(Uint8List.fromList(_pw.codeUnits));
  VaultService.instance = vault;
  return vault;
}

Future<void> _pump(WidgetTester tester) async {
  await tester.pumpWidget(
    const MaterialApp(
      home: Scaffold(body: Center(child: DeviceKeySwitch())),
    ),
  );
  await tester.pumpAndSettle();
}

bool _switchValue(WidgetTester tester) =>
    tester.widget<AppSwitch>(find.byType(AppSwitch)).value;

void main() {
  tearDown(() => VaultService.instance = RustVaultService());

  testWidgets('shows the vault state', (tester) async {
    await _unlockedVault(deviceKeyOn: true);
    await _pump(tester);
    expect(_switchValue(tester), isTrue);
  });

  testWidgets('turning on warns, then needs the master password', (
    tester,
  ) async {
    final vault = await _unlockedVault();
    await _pump(tester);

    await tester.tap(find.byType(AppSwitch));
    await tester.pumpAndSettle();
    expect(find.text('Turn on the device Secret Key?'), findsOneWidget);
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'wrong');
    await tester.tap(find.text('Turn On'));
    await tester.pumpAndSettle();
    expect(find.text('Incorrect password. Please try again.'), findsOneWidget);
    expect(vault.deviceKeyOn, isFalse);

    await tester.enterText(find.byType(TextField), _pw);
    await tester.tap(find.text('Turn On'));
    await tester.pumpAndSettle();
    expect(vault.deviceKeyOn, isTrue);
    expect(_switchValue(tester), isTrue);
  });

  testWidgets('cancelling the warning changes nothing', (tester) async {
    final vault = await _unlockedVault();
    await _pump(tester);
    await tester.tap(find.byType(AppSwitch));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(vault.deviceKeyOn, isFalse);
    expect(_switchValue(tester), isFalse);
  });

  testWidgets('turning off needs the master password, no warning', (
    tester,
  ) async {
    final vault = await _unlockedVault(deviceKeyOn: true);
    await _pump(tester);
    await tester.tap(find.byType(AppSwitch));
    await tester.pumpAndSettle();
    expect(find.text('Turn on the device Secret Key?'), findsNothing);
    await tester.enterText(find.byType(TextField), _pw);
    await tester.tap(find.text('Turn Off'));
    await tester.pumpAndSettle();
    expect(vault.deviceKeyOn, isFalse);
    expect(_switchValue(tester), isFalse);
  });
}
