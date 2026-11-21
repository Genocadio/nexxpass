import 'dart:typed_data';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/features/vault/screens/vault_home_screen.dart';
import 'package:nexxpass/services/vault_service.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import '../../helpers/vault_service_fake.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('macOS desktop top search bar renders Finder-native style without inner box',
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
    await fake.addRecord(rust.NewRecord(
      title: 'GitHub Work',
      username: 'user@github.com',
      password: 'secretpassword',
      tags: [],
      recordType: rust.RecordType.login,
      card: null,
      uris: const <rust.RecordUri>[],
    ));
    VaultService.instance = fake;

    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: VaultHomeScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Verify Finder-native search icon is present
    expect(find.byIcon(CupertinoIcons.search), findsOneWidget);

    // Verify TextField decoration has no inner box / fill / borders
    final textField = tester.widget<TextField>(find.byType(TextField).first);
    expect(textField.decoration?.filled, isFalse);
    expect(textField.decoration?.border, equals(InputBorder.none));
    expect(textField.decoration?.enabledBorder, equals(InputBorder.none));
    expect(textField.decoration?.focusedBorder, equals(InputBorder.none));
    expect(textField.decoration?.hintText, isNull);

    // Check parent ConstrainedBox max width is 300 (Finder-like pill search field)
    expect(
      find.byWidgetPredicate(
        (w) => w is ConstrainedBox && w.constraints.maxWidth == 300.0,
      ),
      findsOneWidget,
    );

    // Verify typing text updates query and reveals Finder-native clear icon
    await tester.enterText(find.byType(TextField).first, 'GitHub');
    await tester.pumpAndSettle();

    expect(find.byIcon(CupertinoIcons.clear_circled_solid), findsOneWidget);

    // Tapping clear button clears the search
    await tester.tap(find.byIcon(CupertinoIcons.clear_circled_solid));
    await tester.pumpAndSettle();

    final clearedTextField = tester.widget<TextField>(find.byType(TextField).first);
    expect(clearedTextField.controller?.text, isEmpty);
    expect(find.byIcon(CupertinoIcons.clear_circled_solid), findsNothing);

    // Focus field and verify focus ring
    await tester.tap(find.byType(TextField).first);
    await tester.pumpAndSettle();

    final animatedContainerFinder = find.ancestor(
      of: find.byType(TextField).first,
      matching: find.byType(AnimatedContainer),
    );
    expect(animatedContainerFinder, findsWidgets);
    final animatedContainer = tester.widget<AnimatedContainer>(animatedContainerFinder.first);
    final decoration = animatedContainer.decoration as BoxDecoration;
    expect(decoration.boxShadow, isNotNull);
    expect(decoration.borderRadius, equals(BorderRadius.circular(999)));
  });
}
