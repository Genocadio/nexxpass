import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:nexxpass/app/app.dart';
import 'package:nexxpass/core/rust/api/core.dart';
import 'package:nexxpass/core/rust/frb_generated.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Rust core_version returns expected string and integrates with UI',
      (WidgetTester tester) async {
    // 1. Initialize Rust bridge on device
    await RustLib.init();

    // 2. Direct FFI call test
    final version = coreVersion();
    expect(version, equals('NexxPass Rust Core 0.1.0'));

    // 3. Pump application on device
    await tester.pumpWidget(
      const ProviderScope(
        child: NexxPassApp(),
      ),
    );
    await tester.pumpAndSettle();

    // Verify Onboarding
    expect(find.text('NexxPass'), findsOneWidget);
    expect(find.text('Your passwords, protected.'), findsOneWidget);

    // Navigate to Unlock
    await tester.tap(find.text('Get Started'));
    await tester.pumpAndSettle();
    expect(find.text('Unlock NexxPass'), findsOneWidget);

    // Navigate to Vault
    await tester.tap(find.text('Unlock Vault'));
    await tester.pumpAndSettle();

    // Verify Vault screen displays version from Rust bridge
    expect(find.text('NexxPass Vault'), findsOneWidget);
    expect(find.text('NexxPass Rust Core 0.1.0'), findsOneWidget);
  });
}
