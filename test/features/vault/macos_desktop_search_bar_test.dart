import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/features/vault/screens/vault_home_screen.dart';
import 'package:nexxpass/services/vault_service.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;

import '../../helpers/vault_service_fake.dart';

import 'package:nexxpass/app/tokens.dart';
import 'package:nexxpass/widgets/macos_ui_ref_kit.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'macOS desktop top search bar renders Finder-native style without inner box',
    (WidgetTester tester) async {
      // Set desktop screen size
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final fake = FakeVaultService(hasVault: true);
      await fake.unlockVault(Uint8List.fromList('testpassword123'.codeUnits));
      await fake.addRecord(
        rust.NewRecord(
          title: 'GitHub Work',
          username: 'user@github.com',
          password: 'secretpassword',
          tags: [],
          recordType: rust.RecordType.login,
          card: null,
          uris: const <rust.RecordUri>[],
        ),
      );
      VaultService.instance = fake;

      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: VaultHomeScreen())),
      );
      await tester.pumpAndSettle();

      // The list pane's search pill: an icon, a borderless field and a
      // "Search" hint inside one rounded control.
      final pill = find.byType(MacosSearchPill);
      expect(pill, findsOneWidget);
      expect(
        find.descendant(of: pill, matching: find.byIcon(Icons.search_rounded)),
        findsOneWidget,
      );
      final field = find.descendant(of: pill, matching: find.byType(TextField));
      final textField = tester.widget<TextField>(field);
      expect(textField.decoration?.filled, isFalse);
      expect(textField.decoration?.border, equals(InputBorder.none));
      expect(textField.decoration?.enabledBorder, equals(InputBorder.none));
      expect(textField.decoration?.focusedBorder, equals(InputBorder.none));
      expect(textField.decoration?.hintText, 'Search');

      // Typing filters and reveals the clear button; clearing empties it.
      await tester.enterText(field, 'GitHub');
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.cancel_rounded), findsOneWidget);

      await tester.tap(find.byIcon(Icons.cancel_rounded));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller?.text, isEmpty);
      expect(find.byIcon(Icons.cancel_rounded), findsNothing);

      // Focus draws the accent ring; the corner is the control radius.
      await tester.tap(field);
      await tester.pumpAndSettle();
      final box = tester.widget<AnimatedContainer>(
        find.descendant(of: pill, matching: find.byType(AnimatedContainer)),
      );
      final decoration = box.decoration! as BoxDecoration;
      expect(decoration.borderRadius, BorderRadius.circular(AppRadius.sm));
      expect((decoration.border! as Border).top.width, 1.5);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}
