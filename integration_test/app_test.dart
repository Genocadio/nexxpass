import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:nexxpass/app/app.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/core/rust/frb_generated.dart';
import 'package:path_provider/path_provider.dart';

import '_shared.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Rust core integration: branding + temporary vault round-trip',
      (WidgetTester tester) async {
    await RustLib.init();
    await deleteVaultAtAppDocuments();

    // 1. Direct FFI call — the bridge answers with the core version.
    final version = await rust.coreVersion();
    expect(version, equals('NexxPass Rust Core 0.1.0'));

    // 2. Temporary-vault round-trip through the real Rust bridge.
    final tempDir = await getTemporaryDirectory();
    final path = '${tempDir.path}/integration_test_vault.db';
    try {
      await rust.createVault(
        dbPath: path,
        masterPassword: Uint8List.fromList('TestPw123!'.codeUnits),
      );
      await rust.unlockVault(
        dbPath: path,
        masterPassword: Uint8List.fromList('TestPw123!'.codeUnits),
      );
      expect(await rust.isUnlocked(), isTrue);

      final uuid = await rust.addRecord(
        record: rust.NewRecord(
          title: 'Integration Test Record',
          username: 'test@nexxpass.dev',
          password: 'test-password-123',
          tags: const ['integration'],
          recordType: rust.RecordType.login,
          card: null,
          uris: const <rust.RecordUri>[],),
      );

      final record = await rust.getRecord(uuid: uuid);
      expect(record.title, 'Integration Test Record');
      expect(record.username, 'test@nexxpass.dev');
      expect(record.password, 'test-password-123');

      await rust.lockVault();
      expect(await rust.isUnlocked(), isFalse);
    } finally {
      // Clean up the test database.
      for (final p in [path, '$path-wal', '$path-shm']) {
        final f = File(p);
        if (await f.exists()) await f.delete();
      }
    }

    // 3. UI branding check on the real device.
    await tester.pumpWidget(
      const ProviderScope(child: NexxPassApp()),
    );
    await tester.pumpAndSettle();

    expect(find.text('NexxPass'), findsOneWidget);
    expect(find.text('Your passwords, protected.'), findsOneWidget);
    expect(find.text('Get Started'), findsOneWidget);
  });
}