import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/autofill/autofill_platform_service.dart';
import 'package:nexxpass/features/vault/screens/vault_home_screen.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/autofill_platform_service_fake.dart';
import '../../helpers/vault_service_fake.dart';

void main() {
  late FakeVaultService fakeVault;
  late FakeAutofillPlatformService fakePlatform;

  const existingPassword = 'old-password-123';
  const capturedPassword = 'new-password-789';

  setUp(() async {
    fakeVault = FakeVaultService(hasVault: true);
    await fakeVault.unlockVault(
      Uint8List.fromList('testpassword123'.codeUnits),
    );
    // Every record lives in a folder; the vault's only one receives saves.
    await fakeVault.addFolder(name: 'Personal');
    await fakeVault.addRecord(
      rust.NewRecord(
        title: 'google.com',
        username: 'test@gmail.com',
        password: existingPassword,
        url: 'https://google.com',
        tags: ['web'],
        recordType: rust.RecordType.login,
        card: null,
        uris: const <rust.RecordUri>[],
      ),
    );
    VaultService.instance = fakeVault;

    fakePlatform = FakeAutofillPlatformService();
    // A capture queued while the vault was locked, for the same site and
    // username as the record above.
    fakePlatform.pendingSaves.add(
      jsonEncode({
        'title': 'google.com',
        'username': 'test@gmail.com',
        'password': capturedPassword,
        'url': 'https://google.com',
        'package': 'com.android.chrome',
        'timestamp': 0,
      }),
    );
    AutofillPlatformService.instance = fakePlatform;
  });

  tearDown(() {
    AutofillPlatformService.instance = const ChannelAutofillPlatformService();
  });

  Future<String> storedPassword() async {
    final records = await fakeVault.listRecords();
    return (await fakeVault.getRecord(records.first.uuid)).password;
  }

  testWidgets(
    'conflicting capture asks before writing; Update overwrites in place',
    (tester) async {
      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: VaultHomeScreen())),
      );
      await tester.pumpAndSettle();

      // The dialog is offered instead of a silent duplicate/overwrite.
      expect(find.text('Update saved login?'), findsOneWidget);
      expect(find.textContaining('already saved'), findsOneWidget);

      // Nothing has been written yet.
      expect((await fakeVault.listRecords()).length, 1);
      expect(await storedPassword(), existingPassword);

      await tester.tap(find.text('Update'));
      await tester.pumpAndSettle();

      expect(find.text('Update saved login?'), findsNothing);
      final records = await fakeVault.listRecords();
      expect(records.length, 1);
      expect(await storedPassword(), capturedPassword);
    },
  );

  testWidgets('Discard writes nothing and keeps the vault record intact', (
    tester,
  ) async {
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: VaultHomeScreen())),
    );
    await tester.pumpAndSettle();

    expect(find.text('Update saved login?'), findsOneWidget);

    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();

    expect(find.text('Update saved login?'), findsNothing);
    expect((await fakeVault.listRecords()).length, 1);
    expect(await storedPassword(), existingPassword);
    // A discard is final — the capture is not pushed back into the queue.
    expect(fakePlatform.requeuedSaves, isEmpty);
  });

  testWidgets('Save as new keeps both records', (tester) async {
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: VaultHomeScreen())),
    );
    await tester.pumpAndSettle();

    // The conflict dialog's "keep both" action is labelled "New" now.
    await tester.tap(find.widgetWithText(OutlinedButton, 'New'));
    await tester.pumpAndSettle();

    expect(find.text('Update saved login?'), findsNothing);
    final records = await fakeVault.listRecords();
    expect(records.length, 2);
    expect(await storedPassword(), existingPassword);
  });
}
