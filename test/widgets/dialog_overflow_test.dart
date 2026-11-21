import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/features/settings/widgets/export_vault_dialog.dart';
import 'package:nexxpass/features/settings/widgets/import_data_dialog.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../helpers/vault_service_fake.dart';

/// Pumps [dialog] inside a real `showDialog` route (so the AlertDialog's
/// inset/width constraints apply) on a small phone at a large text scale.
/// Any RenderFlex overflow is reported as a FlutterError and fails the test.
Future<void> _pumpDialog(
  WidgetTester tester,
  Widget dialog, {
  required Size size,
  required double textScale,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () =>
                    showDialog<void>(context: context, builder: (_) => dialog),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  late FakeVaultService fakeVault;

  setUp(() async {
    fakeVault = FakeVaultService(hasVault: true);
    await fakeVault.unlockVault(encodeMasterPassword('testpassword123'));
    await fakeVault.addFolder(name: 'Personal');
    VaultService.instance = fakeVault;
  });

  tearDown(() => VaultService.instance = RustVaultService());

  const sizes = <String, Size>{
    'small phone': Size(320, 568),
    'phone': Size(360, 740),
  };
  const scales = <double>[1.0, 1.6];

  for (final entry in sizes.entries) {
    for (final scale in scales) {
      final label = '${entry.key} @ ${scale}x text';

      testWidgets('ExportVaultDialog (encrypted) has no overflow: $label', (
        tester,
      ) async {
        await _pumpDialog(
          tester,
          const ExportVaultDialog(),
          size: entry.value,
          textScale: scale,
        );
        expect(tester.takeException(), isNull);
      });

      testWidgets('ExportVaultDialog (JSON) has no overflow: $label', (
        tester,
      ) async {
        await _pumpDialog(
          tester,
          const ExportVaultDialog(),
          size: entry.value,
          textScale: scale,
        );
        await tester.tap(find.byType(SegmentedButton<ExportVaultType>));
        // Select the JSON segment.
        await tester.tap(find.textContaining('JSON'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });

      testWidgets('ImportDataDialog has no overflow: $label', (tester) async {
        await _pumpDialog(
          tester,
          const ImportDataDialog(),
          size: entry.value,
          textScale: scale,
        );
        expect(tester.takeException(), isNull);
      });
    }
  }
}
