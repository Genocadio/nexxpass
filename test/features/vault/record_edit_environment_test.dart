import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexxpass/core/rust_api.dart' as rust;
import 'package:nexxpass/features/vault/screens/record_edit_screen.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/env_rust_api_fake.dart';
import '../../helpers/vault_service_fake.dart';

void main() {
  late FakeVaultService fakeVault;

  setUpAll(initializeEnvRustApiFake);

  setUp(() async {
    fakeVault = FakeVaultService(hasVault: true);
    await fakeVault.unlockVault(
      Uint8List.fromList('testpassword123'.codeUnits),
    );
    await fakeVault.addFolder(name: 'Personal');
    VaultService.instance = fakeVault;
  });

  Future<void> pumpEditor(WidgetTester tester, {String? uuid}) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: RecordEditScreen(
            uuid: uuid,
            initialKind: uuid == null ? 'environment' : null,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> save(WidgetTester tester) async {
    final button = find.text('Save');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  testWidgets('a new environment saves its project, stage and variables', (
    tester,
  ) async {
    await pumpEditor(tester);

    await tester.enterText(find.byKey(const ValueKey('env-project')), 'shop');
    await tester.tap(find.widgetWithText(ActionChip, 'production'));
    await tester.pumpAndSettle();

    // Pasting a .env adds its variables; secrets start masked.
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => call.method == 'Clipboard.getData'
          ? {'text': 'PORT=8080\nSTRIPE_KEY=sk_live_1\n'}
          : null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('env-paste')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('env-add')));
    await tester.pumpAndSettle();
    final keyFields = find.widgetWithText(TextField, 'NAME');
    await tester.enterText(keyFields.last, 'LOG_LEVEL');
    final valueFields = find.widgetWithText(TextField, 'value');
    await tester.enterText(valueFields.last, 'info');

    await save(tester);

    final records = await fakeVault.listRecords();
    expect(records, hasLength(1));
    expect(records.single.recordType, 'environment');
    final saved = await fakeVault.getRecord(records.single.uuid);
    expect(saved.title, 'shop · production');
    final env = saved.environment!;
    expect(env.project, 'shop');
    expect(env.stage, 'production');
    expect(env.protected, isTrue, reason: 'production starts protected');
    expect(env.entries.map((e) => '${e.key}=${e.value}'), [
      'PORT=8080',
      'STRIPE_KEY=sk_live_1',
      'LOG_LEVEL=info',
    ]);
    expect(env.entries.firstWhere((e) => e.key == 'STRIPE_KEY').secret, true);
    expect(env.entries.firstWhere((e) => e.key == 'PORT').secret, false);
  });

  testWidgets('an invalid variable name is refused with a reason', (
    tester,
  ) async {
    await pumpEditor(tester);
    await tester.enterText(find.byKey(const ValueKey('env-project')), 'shop');
    await tester.tap(find.byKey(const ValueKey('env-add')));
    await tester.pumpAndSettle();
    // The key field only accepts name characters; an empty name with a
    // value is the reachable mistake.
    await tester.enterText(
      find.widgetWithText(TextField, 'value').last,
      'orphan',
    );
    await save(tester);
    expect(find.text('Every value needs a variable name.'), findsOneWidget);
    expect(await fakeVault.listRecords(), isEmpty);
  });

  testWidgets('editing keeps the stage and adds a variable', (tester) async {
    final uuid = await fakeVault.addRecord(
      rust.NewRecord(
        title: 'api · dev',
        username: '',
        password: '',
        tags: const [],
        recordType: rust.RecordType.environment,
        uris: const [],
        folderUuid: (await fakeVault.listFolders()).first.uuid,
        environment: const rust.EnvironmentData(
          project: 'api',
          stage: 'dev',
          protected: false,
          entries: [
            rust.EnvVar(
              key: 'TOKEN',
              value: 't0',
              secret: true,
              note: 'from ops',
              disabled: false,
            ),
          ],
        ),
      ),
    );
    await pumpEditor(tester, uuid: uuid);
    expect(find.text('TOKEN'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('env-add')));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'NAME').last, 'B');
    await tester.enterText(find.widgetWithText(TextField, 'value').last, '2');
    await save(tester);

    final env = (await fakeVault.getRecord(uuid)).environment!;
    expect(env.stage, 'dev');
    expect(env.entries.map((e) => e.key), ['TOKEN', 'B']);
    expect(env.entries.first.note, 'from ops', reason: 'notes ride along');
  });
}
