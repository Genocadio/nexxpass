import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/features/onboarding/screens/onboarding_screen.dart';
import 'package:nexxpass/features/authentication/screens/create_vault_screen.dart';
import 'package:nexxpass/features/authentication/screens/unlock_screen.dart';
import 'package:nexxpass/features/password_generator/screens/password_generator_screen.dart';
import 'package:nexxpass/features/settings/screens/settings_screen.dart';

void main() {
  group('NexxPass UI & Navigation Tests', () {
    testWidgets('NexxPass branding is displayed on Onboarding screen',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: OnboardingScreen(),
        ),
      );
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();

      expect(find.text('NexxPass'), findsOneWidget);
      expect(find.text('Your passwords, protected.'), findsOneWidget);
      expect(find.text('Get Started'), findsOneWidget);
      expect(find.byIcon(Icons.shield_outlined), findsOneWidget);
    });

    testWidgets('CreateVaultScreen displays master password fields and data loss warning',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: CreateVaultScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Choose a master password'), findsOneWidget);
      expect(find.text('Important'), findsOneWidget);
      expect(
        find.textContaining('If you forget this password, your data cannot be recovered.'),
        findsOneWidget,
      );
      expect(find.byType(CheckboxListTile), findsOneWidget);
      expect(find.byType(TextField), findsNWidgets(2));
      expect(find.text('Create Vault'), findsNWidgets(2)); // AppBar + Button
    });

    testWidgets('UnlockScreen displays master password input and unlock button',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: UnlockScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('NexxPass'), findsOneWidget);
      expect(find.text('Enter your master password to unlock your vault.'), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);
      expect(find.text('Unlock'), findsOneWidget);
    });

    testWidgets('PasswordGeneratorScreen displays options and controls',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: PasswordGeneratorScreen(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Password Generator'), findsOneWidget);
      expect(find.text('Options'), findsOneWidget);
      expect(find.byType(Slider), findsOneWidget);
      expect(find.text('Uppercase (A-Z)'), findsOneWidget);
      expect(find.text('Lowercase (a-z)'), findsOneWidget);
      expect(find.text('Digits (0-9)'), findsOneWidget);
      expect(find.text('Symbols (!@#…)'), findsOneWidget);
    });

    testWidgets('SettingsScreen displays security settings, auto-lock and about info',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: SettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Settings'), findsOneWidget);
      expect(find.text('Security'), findsOneWidget);
      expect(find.text('Change master password'), findsOneWidget);
      expect(find.text('Clipboard auto-clear'), findsOneWidget);
      expect(find.text('Auto-lock inactivity'), findsOneWidget);
      expect(find.text('Screen capture protection'), findsOneWidget);
      expect(find.text('About'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Lock Vault Now'),
        100.0,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Lock Vault Now'), findsOneWidget);
    });
  });
}
