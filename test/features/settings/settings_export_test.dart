import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/settings/screens/settings_screen.dart';
import 'package:nexxpass/features/settings/widgets/export_vault_dialog.dart';
import 'package:nexxpass/features/settings/widgets/import_data_dialog.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/vault_service_fake.dart';

void main() {
  late FakeVaultService fakeVault;

  setUp(() async {
    fakeVault = FakeVaultService(
      hasVault: true,
      unlockPassword: 'masterpassword123',
    );
    await fakeVault.unlockVault(encodeMasterPassword('masterpassword123'));
    VaultService.instance = fakeVault;
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
  });

  Widget buildTestApp(Widget child) {
    return ProviderScope(child: MaterialApp(home: child));
  }

  testWidgets(
    'Import & Export settings show actions without static format cards',
    (tester) async {
      await tester.pumpWidget(
        buildTestApp(const ImportExportSettingsScreen(showAppBar: false)),
      );
      await tester.pumpAndSettle();

      expect(find.text('Import data'), findsOneWidget);
      expect(find.text('Export vault'), findsOneWidget);
      expect(find.text('Data Portability'), findsNothing);
      expect(find.text('BACKUP FORMATS & SECURITY'), findsNothing);
      expect(find.text('Encrypted Backup (.nxp)'), findsNothing);
      expect(find.text('Plaintext JSON (.json)'), findsNothing);
    },
  );

  testWidgets('Settings screen contains Export vault option and opens dialog', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(buildTestApp(const SettingsScreen()));
    await tester.pumpAndSettle();

    final categoryTile = find.widgetWithText(ListTile, 'Import & Export');
    await tester.scrollUntilVisible(categoryTile, 100);
    await tester.tap(categoryTile);
    await tester.pumpAndSettle();

    final exportTile = find.widgetWithText(ListTile, 'Export vault');
    await tester.scrollUntilVisible(exportTile, 100);
    expect(exportTile, findsOneWidget);
    expect(
      find.text('Encrypted backup (.nxp) or unencrypted JSON'),
      findsOneWidget,
    );

    // Tap export tile
    await tester.tap(exportTile);
    await tester.pumpAndSettle();

    // Verify dialog opens
    expect(find.byType(ExportVaultDialog), findsOneWidget);
    expect(find.text('Export Vault'), findsOneWidget);
  });

  testWidgets(
    'ExportVaultDialog defaults to Encrypted .nxp with password fields',
    (tester) async {
      await tester.pumpWidget(
        buildTestApp(const Scaffold(body: ExportVaultDialog())),
      );
      await tester.pumpAndSettle();

      expect(find.text('Encrypted (.nxp)'), findsOneWidget);
      expect(find.text('JSON (.json)'), findsOneWidget);
      expect(find.byKey(const Key('export_password_field')), findsOneWidget);
      expect(
        find.byKey(const Key('export_confirm_password_field')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('export_master_password_field')),
        findsOneWidget,
      );

      // Export button should be disabled initially
      final exportBtn = tester.widget<FilledButton>(
        find.byKey(const Key('export_submit_button')),
      );
      expect(exportBtn.onPressed, isNull);
    },
  );

  testWidgets(
    'Switching to JSON shows security warning and requires checkbox',
    (tester) async {
      await tester.pumpWidget(
        buildTestApp(const Scaffold(body: ExportVaultDialog())),
      );
      await tester.pumpAndSettle();

      // Switch to JSON
      await tester.tap(find.text('JSON (.json)'));
      await tester.pumpAndSettle();

      // Warning should appear
      expect(find.text('Security Warning'), findsOneWidget);
      expect(
        find.byKey(const Key('export_acknowledge_checkbox')),
        findsOneWidget,
      );

      // Enter master password
      await tester.enterText(
        find.byKey(const Key('export_master_password_field')),
        'masterpassword123',
      );
      await tester.pumpAndSettle();

      // Export button should still be disabled because checkbox is not checked
      var exportBtn = tester.widget<FilledButton>(
        find.byKey(const Key('export_submit_button')),
      );
      expect(exportBtn.onPressed, isNull);

      // Check the acknowledgement checkbox
      await tester.tap(find.byKey(const Key('export_acknowledge_checkbox')));
      await tester.pumpAndSettle();

      // Now export button should be enabled
      exportBtn = tester.widget<FilledButton>(
        find.byKey(const Key('export_submit_button')),
      );
      expect(exportBtn.onPressed, isNotNull);
    },
  );

  testWidgets('Exporting with incorrect master password shows error message', (
    tester,
  ) async {
    await tester.pumpWidget(
      buildTestApp(const Scaffold(body: ExportVaultDialog())),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('export_password_field')),
      'exportSecret123',
    );
    await tester.enterText(
      find.byKey(const Key('export_confirm_password_field')),
      'exportSecret123',
    );
    await tester.enterText(
      find.byKey(const Key('export_master_password_field')),
      'wrongMasterPass',
    );
    await tester.pumpAndSettle();

    // Tap export
    await tester.tap(find.byKey(const Key('export_submit_button')));
    await tester.pumpAndSettle();

    // Should display invalid master password error
    expect(find.text('Incorrect password. Please try again.'), findsOneWidget);
  });

  testWidgets(
    'Encrypted export saves .nxp file with correct extension and magic',
    (tester) async {
      String? savedFileName;
      Uint8List? savedBytes;

      await fakeVault.addFolder(name: 'Personal');
      await fakeVault.addRecord(
        rust.NewRecord(
          title: 'GitHub',
          username: 'alice',
          password: 'password123',
          uris: const [],
          recordType: rust.RecordType.login,
          folderUuid: fakeVault.storedFolders.first.uuid,
        ),
      );

      await tester.pumpWidget(
        buildTestApp(
          Scaffold(
            body: ExportVaultDialog(
              onSaveFile: (fileName, bytes) async {
                savedFileName = fileName;
                savedBytes = bytes;
                return '/tmp/$fileName';
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('export_password_field')),
        'exportPass123',
      );
      await tester.enterText(
        find.byKey(const Key('export_confirm_password_field')),
        'exportPass123',
      );
      await tester.enterText(
        find.byKey(const Key('export_master_password_field')),
        'masterpassword123',
      );
      await tester.pumpAndSettle();

      // Tap export
      await tester.tap(find.byKey(const Key('export_submit_button')));
      await tester.pumpAndSettle();

      expect(savedFileName, isNotNull);
      expect(savedFileName!.endsWith('.nxp'), isTrue);
      expect(savedBytes, isNotNull);
      // In our fake implementation, encrypted exports prepend b"NEXP"
      expect(savedBytes!.sublist(0, 4), equals(utf8.encode('NEXP')));
    },
  );

  testWidgets('Plaintext JSON export saves .json file', (tester) async {
    String? savedFileName;
    Uint8List? savedBytes;

    await fakeVault.addFolder(name: 'Work');
    await fakeVault.addRecord(
      rust.NewRecord(
        title: 'GitLab',
        username: 'bob',
        password: 'secretPassword',
        uris: const [],
        recordType: rust.RecordType.login,
        folderUuid: fakeVault.storedFolders.first.uuid,
      ),
    );

    await tester.pumpWidget(
      buildTestApp(
        Scaffold(
          body: ExportVaultDialog(
            onSaveFile: (fileName, bytes) async {
              savedFileName = fileName;
              savedBytes = bytes;
              return '/tmp/$fileName';
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Select JSON
    await tester.tap(find.text('JSON (.json)'));
    await tester.pumpAndSettle();

    // Check acknowledgement
    await tester.tap(find.byKey(const Key('export_acknowledge_checkbox')));
    await tester.pumpAndSettle();

    // Enter master password
    await tester.enterText(
      find.byKey(const Key('export_master_password_field')),
      'masterpassword123',
    );
    await tester.pumpAndSettle();

    // Tap export
    await tester.tap(find.byKey(const Key('export_submit_button')));
    await tester.pumpAndSettle();

    expect(savedFileName, isNotNull);
    expect(savedFileName!.endsWith('.json'), isTrue);
    expect(savedBytes, isNotNull);

    final jsonStr = utf8.decode(savedBytes!);
    final decoded = jsonDecode(jsonStr) as Map<String, dynamic>;
    expect(decoded['format'], equals('nexxpass_json'));
    expect(decoded['records'], isNotEmpty);
  });

  testWidgets('ImportDataDialog decrypts and imports .nxp payload seamlessly', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await fakeVault.addFolder(name: 'ImportTarget');

    // Create a fake encrypted payload with NEXP header
    final jsonExport = jsonEncode({
      'format': 'nexxpass_json',
      'version': 1,
      'folders': <Map<String, dynamic>>[],
      'records': [
        {
          'uuid': 'rec-imported-1',
          'record_type': 'login',
          'title': 'Exported AWS Account',
          'username': 'admin@company.com',
          'password': 'SuperPassword999',
          'created_at': 1700000000,
          'updated_at': 1700000000,
        },
      ],
    });

    final payload = Uint8List.fromList([
      ...utf8.encode('NEXP'),
      ...utf8.encode(jsonExport),
    ]);

    await tester.pumpWidget(
      buildTestApp(
        Scaffold(
          body: ImportDataDialog(
            initialPayloadBytes: payload,
            initialExportPassword: 'backupPassword123',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Tap Import Vault
    final importButton = find.text('Import Vault');
    expect(importButton, findsOneWidget);
    await tester.tap(importButton);
    await tester.pumpAndSettle();

    // Should succeed and show summary
    expect(find.text('Import Complete'), findsOneWidget);
  });
}
