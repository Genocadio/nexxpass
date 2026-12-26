import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/services/totp_service.dart';
import 'package:nexxpass/widgets/totp_code_view.dart';

import '../helpers/totp_service_fake.dart';

void main() {
  late FakeTotpService fakeTotp;

  setUp(() {
    fakeTotp = FakeTotpService(codes: ['123456', '654321']);
    TotpService.instance = fakeTotp;
  });

  tearDown(() {
    TotpService.instance = RustTotpService();
  });

  group('countdown helpers', () {
    test('totpRemainingFor counts down inside the step and wraps', () {
      expect(totpRemainingFor(30, 0), 30);
      expect(totpRemainingFor(30, 1), 29);
      expect(totpRemainingFor(30, 29), 1);
      expect(totpRemainingFor(30, 30), 30);
      expect(totpRemainingFor(30, 59), 1);
      // 1_000_000_000 % 30 == 10, so the step is 10s in → 20s left.
      expect(totpRemainingFor(30, 1_000_000_000), 20);
    });

    test('totpRemainingFor never returns 0 or a negative', () {
      // Pre-epoch clocks clamp, a nonsense period falls back to the default
      // 30 — so t=10 under either leaves 20s, exactly as a real period would.
      expect(totpRemainingFor(30, -5), 30);
      expect(totpRemainingFor(0, 10), 20);
      expect(totpRemainingFor(-1, 10), 20);
      for (var t = 0; t < 90; t++) {
        final r = totpRemainingFor(30, t);
        expect(r, inInclusiveRange(1, 30));
      }
    });

    test('formatTotpCode groups 6- and 8-digit codes', () {
      expect(formatTotpCode('123456'), '123 456');
      expect(formatTotpCode('12345678'), '1234 5678');
      expect(formatTotpCode('12345'), '12345');
      expect(formatTotpCode(''), '');
    });
  });

  Future<DateTime> pumpView(
    WidgetTester tester, {
    required int Function() epoch,
    String stored = 'JBSWY3DPEHPK3PXP',
    ValueChanged<String>? onCopied,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TotpCodeView(
            stored: stored,
            onCopied: onCopied,
            now: () => DateTime.fromMillisecondsSinceEpoch(epoch() * 1000),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return DateTime.fromMillisecondsSinceEpoch(epoch() * 1000);
  }

  testWidgets('shows the code and ticks the countdown without re-fetching', (
    tester,
  ) async {
    // Epoch 1000 sits 10s into a step that began at 990 → 20s left.
    var epoch = 1000;
    await pumpView(tester, epoch: () => epoch);

    expect(find.text('123 456'), findsOneWidget);
    expect(find.text('20s'), findsOneWidget);
    expect(fakeTotp.generatedFor, hasLength(1));

    epoch = 1005; // still the same step: only the local countdown moves.
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    expect(find.text('15s'), findsOneWidget);
    expect(find.text('123 456'), findsOneWidget);
    expect(
      fakeTotp.generatedFor,
      hasLength(1),
      reason: 'the bridge is hit once per step, not once per second',
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('regenerates the code when the step rolls over', (tester) async {
    var epoch = 1010; // 10s left in this step.
    await pumpView(tester, epoch: () => epoch);
    expect(find.text('10s'), findsOneWidget);
    expect(fakeTotp.generatedFor, hasLength(1));

    epoch = 1020; // exactly the next step's first second.
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    expect(fakeTotp.generatedFor, hasLength(2));
    expect(find.text('654 321'), findsOneWidget);
    expect(find.text('30s'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('tapping the code copies it and reports it to the screen', (
    tester,
  ) async {
    String? clipboardText;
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

    String? copied;
    var epoch = 1000;
    await pumpView(
      tester,
      epoch: () => epoch,
      onCopied: (code) => copied = code,
    );

    await tester.tap(find.byTooltip('Copy code'));
    await tester.pumpAndSettle();

    expect(clipboardText, '123456');
    expect(copied, '123456');

    // The auto-clear timer the copy started must not outlive the test.
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
    expect(clipboardText, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an unparseable secret shows its reason instead of a code', (
    tester,
  ) async {
    await pumpView(tester, epoch: () => 1000, stored: 'not!base32');

    expect(find.textContaining('not base32'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an empty secret renders nothing and never hits the bridge', (
    tester,
  ) async {
    await pumpView(tester, epoch: () => 1000, stored: '');

    expect(find.byType(TotpCodeView), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.textContaining('123'), findsNothing);
    expect(fakeTotp.generatedFor, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });
}
