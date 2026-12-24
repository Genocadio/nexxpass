import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/vault/screens/record_detail_screen.dart';
import 'package:nexxpass/services/totp_service.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/totp_service_fake.dart';
import '../../helpers/vault_service_fake.dart';

void main() {
  late FakeVaultService fakeVault;
  late FakeTotpService fakeTotp;
  String? clipboardText;

  setUp(() async {
    fakeVault = FakeVaultService(hasVault: true);
    await fakeVault.unlockVault(
      Uint8List.fromList('testpassword123'.codeUnits),
    );
    VaultService.instance = fakeVault;
    fakeTotp = FakeTotpService(codes: ['654321']);
    TotpService.instance = fakeTotp;

    clipboardText = null;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboardText = (call.arguments as Map)['text'] as String?;
        return null;
      }
      if (call.method == 'Clipboard.getData') {
        return clipboardText == null
            ? null
            : <String, dynamic>{'text': clipboardText};
      }
      return null;
    });
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.nexxserve.nexxpass/platform'),
      (call) async {
        if (call.method == 'setSensitiveClip') {
          clipboardText = (call.arguments as Map)['text'] as String?;
        } else if (call.method == 'clearSensitiveClip') {
          clipboardText = '';
        }
        return null;
      },
    );
  });

  tearDown(() {
    TotpService.instance = RustTotpService();
    VaultService.instance = RustVaultService();
  });

  Future<void> pumpDetail(WidgetTester tester, String uuid) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(home: RecordDetailScreen(uuid: uuid)),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a login with 2FA shows its live code alongside the password', (
    tester,
  ) async {
    final uuid = await fakeVault.addRecord(
      rust.NewRecord(
        title: 'GitHub',
        username: 'ada',
        password: 'hunter2',
        totpSecret: 'JBSWY3DPEHPK3PXP',
        tags: const [],
        recordType: rust.RecordType.login,
        card: null,
        uris: const [],
      ),
    );

    await pumpDetail(tester, uuid);

    expect(find.text('Username'), findsOneWidget);
    expect(find.text('Password'), findsOneWidget);
    expect(find.text('Authenticator code'), findsOneWidget);
    expect(find.text('654 321'), findsOneWidget);
    expect(find.textContaining(RegExp(r'^\d+s$')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an authenticator record leads with a large code, nothing else', (
    tester,
  ) async {
    final uuid = await fakeVault.addRecord(
      rust.NewRecord(
        title: 'GitHub 2FA',
        username: '',
        password: '',
        totpSecret: 'JBSWY3DPEHPK3PXP',
        tags: const [],
        recordType: rust.RecordType.authenticator,
        card: null,
        uris: const [],
      ),
    );

    await pumpDetail(tester, uuid);

    expect(find.text('Authenticator code'), findsOneWidget);
    expect(find.text('654 321'), findsOneWidget);
    // No credential tiles: there is nothing to fill in.
    expect(find.text('Username'), findsNothing);
    expect(find.text('Password'), findsNothing);
    // Large presentation: the code is the subject of the screen.
    final code = tester.widget<Text>(find.text('654 321'));
    expect(code.style!.fontSize, 34);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('tapping the code copies it through the auto-clearing clipboard', (
    tester,
  ) async {
    final uuid = await fakeVault.addRecord(
      rust.NewRecord(
        title: 'GitHub',
        username: 'ada',
        password: 'hunter2',
        totpSecret: 'JBSWY3DPEHPK3PXP',
        tags: const [],
        recordType: rust.RecordType.login,
        card: null,
        uris: const [],
      ),
    );

    await pumpDetail(tester, uuid);

    await tester.tap(find.byTooltip('Copy code'));
    await tester.pumpAndSettle();

    expect(clipboardText, '654321');
    expect(find.textContaining('Authenticator code copied'), findsOneWidget);

    // Let the 4s confirmation and the clipboard auto-clear timers both fire so
    // no timer outlives the test.
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
    expect(clipboardText, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a record with no authenticator shows no code tile', (
    tester,
  ) async {
    final uuid = await fakeVault.addRecord(
      rust.NewRecord(
        title: 'Plain',
        username: 'ada',
        password: 'hunter2',
        tags: const [],
        recordType: rust.RecordType.login,
        card: null,
        uris: const [],
      ),
    );

    await pumpDetail(tester, uuid);

    expect(find.text('Authenticator code'), findsNothing);
    expect(fakeTotp.generatedFor, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a login with no 2FA offers an "Add 2FA" action', (tester) async {
    final uuid = await fakeVault.addRecord(
      rust.NewRecord(
        title: 'Plain',
        username: 'ada',
        password: 'hunter2',
        tags: const [],
        recordType: rust.RecordType.login,
        card: null,
        uris: const [],
      ),
    );

    await pumpDetail(tester, uuid);

    expect(find.text('Add 2FA'), findsOneWidget);
    expect(
      find.text('Link an authenticator code to this entry'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a login that already has 2FA is never offered it again', (
    tester,
  ) async {
    final uuid = await fakeVault.addRecord(
      rust.NewRecord(
        title: 'GitHub',
        username: 'ada',
        password: 'hunter2',
        totpSecret: 'JBSWY3DPEHPK3PXP',
        tags: const [],
        recordType: rust.RecordType.login,
        card: null,
        uris: const [],
      ),
    );

    await pumpDetail(tester, uuid);

    expect(find.text('Add 2FA'), findsNothing);
    expect(find.text('Authenticator code'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a card is never offered 2FA', (tester) async {
    final uuid = await fakeVault.addRecord(
      rust.NewRecord(
        title: 'Visa',
        username: '',
        password: '',
        tags: const [],
        recordType: rust.RecordType.card,
        card: const rust.CardData(
          cardholderName: 'ADA LOVELACE',
          number: '4111111111111111',
          expMonth: 3,
          expYear: 2029,
          code: '123',
          brand: 'Visa',
        ),
        uris: const [],
      ),
    );

    await pumpDetail(tester, uuid);

    expect(find.text('Add 2FA'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
