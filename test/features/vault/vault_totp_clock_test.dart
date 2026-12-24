import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/autofill/autofill_platform_service.dart';
import 'package:nexxpass/features/vault/screens/vault_home_screen.dart';
import 'package:nexxpass/services/clipboard_service.dart';
import 'package:nexxpass/services/totp_service.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/autofill_platform_service_fake.dart';
import '../../helpers/totp_service_fake.dart';
import '../../helpers/vault_service_fake.dart';

import 'package:nexxpass/widgets/rounded_progress_ring.dart';

void main() {
  late FakeVaultService fakeVault;
  late FakeTotpService fakeTotp;
  late String? clipboardText;

  setUp(() async {
    fakeVault = FakeVaultService(hasVault: true);
    await fakeVault.unlockVault(
      Uint8List.fromList('testpassword123'.codeUnits),
    );
    // One standalone authenticator — the row the clock ring belongs to.
    await fakeVault.addRecord(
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
    VaultService.instance = fakeVault;
    AutofillPlatformService.instance = FakeAutofillPlatformService();

    fakeTotp = FakeTotpService(codes: ['123456']);
    TotpService.instance = fakeTotp;

    // Same clipboard mock pattern as widget_test.dart: the auto-clearing
    // clipboard writes through both the platform channel and the custom
    // sensitive-clip channel.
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
    AutofillPlatformService.instance = const ChannelAutofillPlatformService();
    ClipboardService.instance.cancelPendingClear();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.nexxserve.nexxpass/platform'),
      null,
    );
  });

  /// A phone: the dashboard's scope cards (a window 768 or wider gets the
  /// tablet layout instead).
  Future<void> pumpHome(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: VaultHomeScreen())),
    );
    await tester.pumpAndSettle();
  }

  /// The dashboard lists no rows — the clock lives on a list page.
  Future<void> openAllList(WidgetTester tester) async {
    await tester.tap(find.text('All').last);
    await tester.pumpAndSettle();
  }

  testWidgets('the list shows the live code beside its countdown ring', (
    tester,
  ) async {
    await pumpHome(tester);
    await openAllList(tester);

    // The row answers "what's the code?" on its own — no detail screen.
    expect(find.byTooltip('Copy 2FA code'), findsOneWidget);
    expect(find.text('123 456'), findsOneWidget);
    // Generated for the row on mount, once, rather than waiting on a tap.
    expect(fakeTotp.generatedFor, ['JBSWY3DPEHPK3PXP']);

    // The ring counts the current step down off the wall clock.
    final before = tester
        .widget<RoundedProgressRing>(find.byType(RoundedProgressRing))
        .value;
    await tester.pump(const Duration(seconds: 1));
    final after = tester
        .widget<RoundedProgressRing>(find.byType(RoundedProgressRing))
        .value;
    expect(before, inInclusiveRange(0.0, 1.0));
    expect(after, isNot(before));
  });

  testWidgets('tapping the code copies it without opening the record', (
    tester,
  ) async {
    await pumpHome(tester);
    await openAllList(tester);

    // A bare MaterialApp has no GoRouter: if this tap bubbled to the row's
    // onTap, context.push would throw and fail the test right here.
    await tester.tap(find.byTooltip('Copy 2FA code'));
    await tester.pumpAndSettle();

    // The code was already in hand, so copying does not hit the bridge again.
    expect(fakeTotp.generatedFor, ['JBSWY3DPEHPK3PXP']);
    expect(clipboardText, '123456');
    expect(find.text('2FA code copied'), findsOneWidget);
    // Copying is not a navigation: the code stays on the row.
    expect(find.text('123 456'), findsOneWidget);

    // The clock morphed into a checkmark while the copy is confirmed.
    expect(find.byIcon(Icons.check), findsOneWidget);

    // Confirmation reverts; the clock resumes its countdown.
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.check), findsNothing);
    expect(find.byIcon(Icons.schedule), findsOneWidget);

    // The copy's 30s auto-clear timer outlives the test (teardown runs after
    // the binding checks for pending timers), so cancel it here.
    ClipboardService.instance.cancelPendingClear();
  });
}
