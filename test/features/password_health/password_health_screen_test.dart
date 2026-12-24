import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/password_health/screens/password_health_screen.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/vault_service_fake.dart';

void main() {
  late FakeVaultService fakeVault;

  setUp(() async {
    fakeVault = FakeVaultService(hasVault: true);
    await fakeVault.unlockVault(
      Uint8List.fromList('testpassword123'.codeUnits),
    );
    VaultService.instance = fakeVault;
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
  });

  Future<void> pumpScreen(WidgetTester tester) async {
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: PasswordHealthScreen())),
    );
    await tester.pumpAndSettle();
  }

  /// The fake scores by length: <12 chars → 1 (weak), ≥12 → 4 (strong).
  Future<void> addLogin(String title, String password, {String? totp}) async {
    await fakeVault.addRecord(
      rust.NewRecord(
        title: title,
        username: '$title@example.com',
        password: password,
        totpSecret: totp,
        tags: const [],
        recordType: rust.RecordType.login,
        uris: const [],
      ),
    );
  }

  testWidgets('reports weak, reused and 2FA-less logins', (tester) async {
    await addLogin('Alpha', 'short');
    await addLogin('Beta', 'short');
    await addLogin(
      'Gamma',
      'correct-horse-battery-staple',
      totp: 'JBSWY3DPEHPK3PXP',
    );

    await pumpScreen(tester);

    expect(find.text('Password health'), findsOneWidget);
    expect(find.text('Weak passwords'), findsOneWidget);
    expect(find.text('Reused passwords'), findsOneWidget);
    expect(find.text('2 entries share a password'), findsOneWidget);
    // The weak list names the offending entries… (each also appears in the
    // reuse group below — same password, two problems.)
    expect(find.text('Alpha'), findsWidgets);
    expect(find.text('Beta'), findsWidgets);
    // …and every row carries a verdict.
    expect(find.textContaining('Crackable in minutes'), findsWidgets);

    // The 2FA section sits below the fold of the lazy ListView.
    await tester.scrollUntilVisible(find.text('Without 2FA'), 300);
    await tester.pumpAndSettle();
    expect(find.text('2 logins rely on the password alone'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a clean vault reports no problems', (tester) async {
    await addLogin(
      'Gamma',
      'correct-horse-battery-staple',
      totp: 'JBSWY3DPEHPK3PXP',
    );

    await pumpScreen(tester);

    expect(find.text('Weak passwords'), findsNothing);
    expect(find.text('Reused passwords'), findsNothing);
    expect(find.text('0'), findsWidgets);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an empty vault explains there is nothing to audit', (
    tester,
  ) async {
    await pumpScreen(tester);

    expect(find.text('Nothing to audit yet'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('strong, unique passwords with 2FA show zero issues', (
    tester,
  ) async {
    await addLogin(
      'Alpha',
      'correct-horse-battery-staple',
      totp: 'JBSWY3DPEHPK3PXP',
    );
    await addLogin(
      'Beta',
      'an-even-longer-passphrase-here',
      totp: 'JBSWY3DPEHPK3PXP',
    );

    await pumpScreen(tester);

    expect(find.text('Weak passwords'), findsNothing);
    expect(find.text('Reused passwords'), findsNothing);
    expect(find.text('Without 2FA'), findsNothing);
    expect(find.text('2'), findsWidgets, reason: 'two audited logins');
    await tester.pumpWidget(const SizedBox());
  });
}
