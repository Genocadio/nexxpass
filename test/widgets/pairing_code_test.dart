import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexxpass/widgets/pairing_code.dart';

void main() {
  test('100 distinct emoji, one per value of the last two digits', () {
    expect(PairingCode.emoji, hasLength(100));
    expect(PairingCode.emoji.map((e) => e.$1).toSet(), hasLength(100));
  });

  test('the code picks one number or one emoji, the same on every device', () {
    // Even hundreds: a number from 0 to 99, without padding.
    expect(PairingCode.isEmoji('482007'), isFalse);
    expect(PairingCode.shown('482007'), '7');
    expect(PairingCode.shown('482042'), '42');
    expect(PairingCode.spoken('482042'), '42');
    // Odd hundreds: an emoji.
    expect(PairingCode.isEmoji('482199'), isTrue);
    expect(PairingCode.shown('482199'), '🏠');
    expect(PairingCode.shown('000100'), '🐶');
    expect(PairingCode.spoken('000101'), 'cat');
  });

  test('both forms come up', () {
    final rng = Random(3);
    final forms = {
      for (var i = 0; i < 200; i++)
        PairingCode.isEmoji(rng.nextInt(1000000).toString().padLeft(6, '0')),
    };
    expect(forms, {true, false});
  });

  test('decoys keep the form and never show the code or each other', () {
    final rng = Random(7);
    for (var i = 0; i < 500; i++) {
      final code = rng.nextInt(1000000).toString().padLeft(6, '0');
      final d = PairingCode.decoys(code, random: rng);
      expect(d, hasLength(2));
      final all = [code, ...d];
      expect(all.map(PairingCode.shown).toSet(), hasLength(3));
      expect(all.map(PairingCode.isEmoji).toSet(), {PairingCode.isEmoji(code)});
    }
  });

  Future<List<bool>> pumpChoices(WidgetTester tester, String code) async {
    final picks = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PairingCodeChoices(code: code, onPicked: picks.add),
        ),
      ),
    );
    return picks;
  }

  testWidgets('approving means tapping the matching one', (tester) async {
    final picks = await pumpChoices(tester, '482042');
    expect(find.byType(PairingCodeView), findsNWidgets(3));
    expect(find.text('42'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('pairing-choice-482042')));
    expect(picks, [true]);

    final wrong = find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('pairing-choice-') &&
          w.key != const ValueKey('pairing-choice-482042'),
    );
    await tester.tap(wrong.first);
    await tester.tap(find.text('None of these'));
    expect(picks, [true, false, false]);
  });

  testWidgets('an emoji code offers three emoji and no switch', (tester) async {
    await pumpChoices(tester, '000100');
    expect(find.text('🐶'), findsOneWidget);
    expect(find.text('123'), findsNothing);
    expect(find.text('😀'), findsNothing);
  });
}
