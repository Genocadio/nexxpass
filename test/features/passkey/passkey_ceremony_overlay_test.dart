import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/passkey/passkey_ceremony.dart';
import 'package:nexxpass/features/passkey/passkey_ceremony_overlay.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/biometric_unlock_service_fake.dart';
import '../../helpers/passkey_platform_service_fake.dart';
import '../../helpers/vault_service_fake.dart';

/// The attach picker as the user sees it: matching logins listed on the
/// card, one tap files the credential, the standalone button mints a record.
void main() {
  late FakeVaultService fakeVault;
  late FakePasskeyPlatformService fakePlatform;
  late PasskeyCeremonyController controller;

  setUp(() async {
    fakeVault = FakeVaultService();
    await fakeVault.unlockVault(encodeMasterPassword('testpassword123'));
    await fakeVault.addFolder(name: 'Personal');

    fakePlatform = FakePasskeyPlatformService();
    controller = PasskeyCeremonyController(
      platform: fakePlatform,
      biometric: FakeBiometricUnlockService(available: true),
    );
    PasskeyCeremonyController.instance = controller;
    VaultService.instance = fakeVault;
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
    PasskeyCeremonyController.instance = PasskeyCeremonyController();
  });

  Future<String> seedLogin() async {
    return fakeVault.addRecord(
      rust.NewRecord(
        title: 'Example login',
        username: 'ada@example.com',
        password: 'hunter2',
        url: 'https://example.com',
        tags: const [],
        recordType: rust.RecordType.login,
        uris: const [],
      ),
    );
  }

  Future<void> startCreate() {
    return controller.handleRequest(const {
      'flow': 'create',
      'requestJson': '{"rp":{"id":"example.com"}}',
      'origin': 'https://example.com',
      'rpId': 'example.com',
    });
  }

  Future<void> pumpOverlay(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(home: Scaffold(body: PasskeyCeremonyOverlay())),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('tapping a listed login files the passkey on it', (tester) async {
    final loginUuid = await seedLogin();
    await startCreate();
    expect(controller.state.status, PasskeyCeremonyStatus.chooseTarget);

    await pumpOverlay(tester);

    expect(find.text('Save passkey for'), findsOneWidget);
    expect(find.text('Example'), findsOneWidget); // the relying party
    expect(find.text('Example login'), findsOneWidget);
    expect(find.text('ada@example.com'), findsOneWidget);
    expect(find.text('New standalone entry'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);

    await tester.tap(find.text('Example login'));
    await tester.pumpAndSettle();

    expect(fakeVault.lastRegisteredRecordUuid, loginUuid);
    final saved = await fakeVault.getRecord(loginUuid);
    expect(saved.passkey, isNotNull);
    expect(saved.recordType, rust.RecordType.login);
    expect(saved.password, 'hunter2');
    // Flush the success card's auto-dismiss timer, then the overlay leaves.
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('Save passkey for'), findsNothing);
  });

  testWidgets('the standalone button mints a new record instead', (
    tester,
  ) async {
    await seedLogin();
    await startCreate();
    expect(controller.state.status, PasskeyCeremonyStatus.chooseTarget);

    await pumpOverlay(tester);

    await tester.tap(find.text('New standalone entry'));
    await tester.pumpAndSettle();

    expect(fakeVault.lastRegisteredRecordUuid, isNull);
    expect(await fakeVault.listRecords(), hasLength(2));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
  });

  testWidgets('cancel aborts without registering anything', (tester) async {
    await seedLogin();
    await startCreate();
    await pumpOverlay(tester);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(fakePlatform.cancelCount, 1);
    expect(fakePlatform.lastCreate, isNull);
    expect(fakeVault.lastRegisteredRecordUuid, isNull);
    expect(controller.state.status, PasskeyCeremonyStatus.idle);
  });
}
