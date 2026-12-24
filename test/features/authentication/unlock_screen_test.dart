import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/features/authentication/screens/unlock_screen.dart';
import 'package:nexxpass/features/biometric/providers/biometric_providers.dart';
import 'package:nexxpass/services/vault_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/vault_service_fake.dart';

import 'package:nexxpass/core/utils/platform_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeVaultService fakeVault;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SettingsStore.init();
    fakeVault = FakeVaultService(
      hasVault: true,
      unlockPassword: 'masterpassword123',
    );
    VaultService.instance = fakeVault;
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
  });

  group('UnlockScreen - Integrated Text Box Unlock & Dynamic Icons', () {
    testWidgets(
      'empty text box without biometrics shows locked icon and no standalone unlock button',
      (tester) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              biometricAvailableProvider.overrideWith((ref) => false),
              biometricEnrolledProvider.overrideWith((ref) => false),
            ],
            child: const MaterialApp(home: UnlockScreen()),
          ),
        );
        await tester.pumpAndSettle();

        // No standalone FilledButton with 'Unlock' text
        expect(find.widgetWithText(FilledButton, 'Unlock'), findsNothing);

        // Suffix icon is locked icon when empty and no biometrics
        final lockFinder = find.byIcon(Icons.lock_outline_rounded);
        expect(lockFinder, findsOneWidget);
        expect(find.byIcon(Icons.fingerprint_rounded), findsNothing);
        expect(find.byIcon(Icons.arrow_forward_rounded), findsNothing);

        // Lock icon is black in light mode and has no accent background
        final lockIcon = tester.widget<Icon>(lockFinder);
        expect(lockIcon.color, const Color(0xFF111114));
      },
    );

    testWidgets(
      'empty text box with biometrics shows biometric quick-unlock icon',
      (tester) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              biometricAvailableProvider.overrideWith((ref) => true),
              biometricEnrolledProvider.overrideWith((ref) => true),
            ],
            child: const MaterialApp(home: UnlockScreen()),
          ),
        );
        await tester.pumpAndSettle();

        // Shows biometric icon when empty with solid accent background
        expect(find.byIcon(Icons.fingerprint_rounded), findsOneWidget);
        expect(find.byIcon(Icons.lock_outline_rounded), findsNothing);
        expect(find.byIcon(Icons.arrow_forward_rounded), findsNothing);

        final bioMaterial = tester.widget<Material>(
          find
              .ancestor(
                of: find.byKey(const Key('unlock_biometric_button')),
                matching: find.byType(Material),
              )
              .first,
        );
        expect(bioMaterial.color, isNotNull);
      },
    );

    testWidgets(
      'typing in text box replaces biometric/locked icon with unlock icon and triggers unlock',
      (tester) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              biometricAvailableProvider.overrideWith((ref) => true),
              biometricEnrolledProvider.overrideWith((ref) => true),
            ],
            child: const MaterialApp(home: UnlockScreen()),
          ),
        );
        await tester.pumpAndSettle();

        // Initially empty -> biometric icon visible
        expect(find.byIcon(Icons.fingerprint_rounded), findsOneWidget);

        // Type password -> biometric disappears, unlock icon appears
        await tester.enterText(find.byType(TextField), 'wrongpassword');
        await tester.pump();

        expect(find.byIcon(Icons.fingerprint_rounded), findsNothing);
        expect(find.byIcon(Icons.arrow_forward_rounded), findsOneWidget);
        expect(find.byKey(const Key('unlock_submit_button')), findsOneWidget);

        final unlockMaterial = tester.widget<Material>(
          find
              .ancestor(
                of: find.byKey(const Key('unlock_submit_button')),
                matching: find.byType(Material),
              )
              .first,
        );
        expect(unlockMaterial.color, isNotNull);

        // Tapping the unlock icon submits the password
        await tester.tap(find.byKey(const Key('unlock_submit_button')));
        await tester.pumpAndSettle();

        expect(
          find.text('Incorrect password. Please try again.'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'clearing the text box reverts back to biometric or locked icon',
      (tester) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              biometricAvailableProvider.overrideWith((ref) => false),
              biometricEnrolledProvider.overrideWith((ref) => false),
            ],
            child: const MaterialApp(home: UnlockScreen()),
          ),
        );
        await tester.pumpAndSettle();

        // Initially locked icon
        expect(find.byIcon(Icons.lock_outline_rounded), findsOneWidget);

        // Enter text -> changes to unlock icon
        await tester.enterText(find.byType(TextField), 'test');
        await tester.pump();
        expect(find.byIcon(Icons.arrow_forward_rounded), findsOneWidget);
        expect(find.byIcon(Icons.lock_outline_rounded), findsNothing);

        // Clear text -> reverts back to locked icon
        await tester.enterText(find.byType(TextField), '');
        await tester.pump();
        expect(find.byIcon(Icons.lock_outline_rounded), findsOneWidget);
        expect(find.byIcon(Icons.arrow_forward_rounded), findsNothing);
      },
    );

    testWidgets('on macOS input box matches macOS rounded corner style', (
      tester,
    ) async {
      final isMac = isMacOSUi;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            biometricAvailableProvider.overrideWith((ref) => false),
            biometricEnrolledProvider.overrideWith((ref) => false),
          ],
          child: const MaterialApp(home: UnlockScreen()),
        ),
      );
      await tester.pumpAndSettle();

      final textField = tester.widget<TextField>(find.byType(TextField));
      final decoration = textField.decoration;
      expect(decoration, isNotNull);

      if (isMac) {
        expect(decoration!.border, isA<OutlineInputBorder>());
        final outlineBorder = decoration.border as OutlineInputBorder;
        expect(outlineBorder.borderRadius, BorderRadius.circular(10));
      }
    });
  });
}
