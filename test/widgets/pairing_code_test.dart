import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/widgets/pairing_code.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SettingsStore.init();
    PairingCode.showEmoji.value = false;
  });

  test('100 distinct emoji, one per pair of digits', () {
    expect(PairingCode.emoji, hasLength(100));
    expect(PairingCode.emoji.map((e) => e.$1).toSet(), hasLength(100));
    expect(PairingCode.emojiOf('000199'), ['🐶', '🐱', '🏠']);
    expect(PairingCode.digits('123456'), '123 456');
    expect(PairingCode.spoken('000199', asEmoji: true), 'dog, cat, house');
  });

  test('decoys never share an emoji with the code or each other', () {
    final rng = Random(7);
    for (var i = 0; i < 500; i++) {
      final code = rng.nextInt(1000000).toString().padLeft(6, '0');
      final d = PairingCode.decoys(code, random: rng);
      expect(d, hasLength(2));
      final groups = [code, ...d]
          .map((c) => [c.substring(0, 2), c.substring(2, 4), c.substring(4)])
          .toList();
      for (var g = 0; g < 3; g++) {
        expect({for (final x in groups) x[g]}, hasLength(3));
      }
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

  testWidgets('approving means tapping the matching code', (tester) async {
    final picks = await pumpChoices(tester, '482913');
    expect(find.byType(PairingCodeView), findsNWidgets(3));
    expect(find.text('482 913'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('pairing-choice-482913')));
    expect(picks, [true]);

    final wrong = find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('pairing-choice-') &&
          w.key != const ValueKey('pairing-choice-482913'),
    );
    await tester.tap(wrong.first);
    await tester.tap(find.text('None of these'));
    expect(picks, [true, false, false]);
  });

  testWidgets('the switch shows every code as emoji, and remembers', (
    tester,
  ) async {
    await pumpChoices(tester, '000199');
    await tester.tap(find.text('😀'));
    await tester.pump();
    expect(find.text('🐶'), findsOneWidget);
    expect(find.text('000 199'), findsNothing);
    expect(SettingsStore.pairingCodeEmoji, isTrue);
  });
}
