import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/vault/screens/record_edit_screen.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/vault_service_fake.dart';

void main() {
  late FakeVaultService fakeVault;

  setUp(() async {
    fakeVault = FakeVaultService(hasVault: true);
    await fakeVault.unlockVault(
      Uint8List.fromList('testpassword123'.codeUnits),
    );
    await fakeVault.addFolder(name: 'Personal');
    VaultService.instance = fakeVault;
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
  });

  /// Pushes the editor on top of a host screen, the way the app does (the
  /// editor is never the first route), so back-navigation behaves as it does
  /// on a device.
  Future<void> pumpEditor(
    WidgetTester tester, {
    String? uuid,
    String? initialKind = 'identity',
  }) async {
    tester.view.physicalSize = const Size(1200, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => RecordEditScreen(
                        uuid: uuid,
                        initialKind: initialKind,
                      ),
                    ),
                  ),
                  child: const Text('open editor'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('open editor'));
    await tester.pumpAndSettle();
  }

  testWidgets('editing an identity keeps its type and its payload', (
    tester,
  ) async {
    final uuid = await fakeVault.addRecord(
      rust.NewRecord(
        title: 'Ada Lovelace',
        username: '',
        password: '',
        url: null,
        notes: null,
        totpSecret: null,
        tags: const [],
        recordType: rust.RecordType.identity,
        folderUuid: null,
        card: null,
        identity: const rust.IdentityData(
          email: 'ada@example.com',
          emails: ['ada@example.com'],
          prefix: '',
          fullName: 'Ada Lovelace',
          givenName: 'Ada',
          middleName: '',
          familyName: 'Lovelace',
          streetAddress: '12 Canal St',
          extendedAddress: '',
          fullAddress: '12 Canal St, London',
          locality: 'London',
          region: '',
          country: 'UK',
          postalCode: 'E1 6AN',
          phone: '',
          phones: [],
          company: '',
          ssn: '',
          passportNumber: '',
          licenseNumber: '',
          linkedCardUuid: null,
        ),
        uris: const [],
      ),
    );

    await pumpEditor(tester, uuid: uuid);

    // The dedicated identity form is loaded.
    expect(find.text('Edit identity'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Full name'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.widgetWithText(TextField, 'Full name'))
          .controller!
          .text,
      'Ada Lovelace',
    );

    await tester.enterText(find.widgetWithText(TextField, 'Title *'), 'Ada L.');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final saved = await fakeVault.getRecord(uuid);
    expect(saved.recordType, rust.RecordType.identity);
    expect(saved.title, 'Ada L.');
    expect(saved.identity?.email, 'ada@example.com');
    expect(saved.identity?.fullName, 'Ada Lovelace');
    expect(saved.identity?.fullAddress, '12 Canal St, London');
    expect(saved.identity?.postalCode, 'E1 6AN');
  });

  testWidgets(
    'adding multiple emails and phones with profile default selection',
    (tester) async {
      await pumpEditor(tester);

      // Enter title and open identity fields
      await tester.enterText(
        find.widgetWithText(TextField, 'Title *'),
        'Personal Profile',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Full name'),
        'John Doe',
      );

      // First email
      await tester.enterText(
        find.widgetWithText(TextField, 'Email (Default)'),
        'john.primary@example.com',
      );

      // Add second email
      await tester.tap(find.text('Add another email'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextField, 'Email 2'),
        'john.work@example.com',
      );

      // Make second email the profile default email
      final starButtons = find.byTooltip('Set as profile default email');
      expect(starButtons, findsWidgets);
      await tester.tap(starButtons.first);
      await tester.pumpAndSettle();

      // First phone
      await tester.enterText(
        find.widgetWithText(TextField, 'Phone (Default)'),
        '+1-555-0100',
      );

      // Add second phone
      await tester.tap(find.text('Add another phone'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextField, 'Phone 2'),
        '+1-555-0200',
      );

      // Save
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      final summaries = fakeVault.storedSummaries;
      expect(summaries.length, 1);
      final saved = await fakeVault.getRecord(summaries.first.uuid);

      expect(saved.recordType, rust.RecordType.identity);
      expect(saved.title, 'Personal Profile');
      expect(saved.identity?.fullName, 'John Doe');
      expect(saved.identity?.emails, [
        'john.primary@example.com',
        'john.work@example.com',
      ]);
      expect(saved.identity?.email, 'john.work@example.com'); // profile default
      expect(saved.identity?.phones, ['+1-555-0100', '+1-555-0200']);
      expect(saved.identity?.phone, '+1-555-0100'); // profile default
    },
  );

  testWidgets('adding inline card details to identity profile', (tester) async {
    await pumpEditor(tester);

    await tester.enterText(
      find.widgetWithText(TextField, 'Title *'),
      'Identity with Card',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Full name'),
      'Jane Smith',
    );

    // Tap Add new card
    await tester.tap(find.text('Add new card'));
    await tester.pumpAndSettle();

    // Fill inline card fields
    await tester.enterText(
      find.widgetWithText(TextField, 'Cardholder name'),
      'Jane Smith',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Card number'),
      '4111111111111111',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Exp month (MM)'),
      '12',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Exp year (YYYY)'),
      '2028',
    );
    await tester.enterText(find.widgetWithText(TextField, 'CVV / CVC'), '123');
    await tester.enterText(
      find.widgetWithText(TextField, 'Brand (Visa, Mastercard, etc.)'),
      'Visa',
    );

    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final summaries = fakeVault.storedSummaries;
    final saved = await fakeVault.getRecord(summaries.first.uuid);

    expect(saved.recordType, rust.RecordType.identity);
    expect(saved.card, isNotNull);
    expect(saved.card?.cardholderName, 'Jane Smith');
    expect(saved.card?.number, '4111111111111111');
    expect(saved.card?.expMonth, 12);
    expect(saved.card?.expYear, 2028);
    expect(saved.card?.code, '123');
    expect(saved.card?.brand, 'Visa');
  });

  testWidgets('linking an existing vault card to identity profile', (
    tester,
  ) async {
    // Add existing card in vault
    final cardUuid = await fakeVault.addRecord(
      rust.NewRecord(
        title: 'Personal Visa Card',
        username: '',
        password: '',
        url: null,
        notes: null,
        totpSecret: null,
        tags: const [],
        recordType: rust.RecordType.card,
        card: const rust.CardData(
          cardholderName: 'Alice Cooper',
          number: '4242424242424242',
          expMonth: 8,
          expYear: 2029,
          code: '999',
          brand: 'Visa',
        ),
        identity: null,
        uris: const [],
      ),
    );

    await pumpEditor(tester);

    await tester.enterText(
      find.widgetWithText(TextField, 'Title *'),
      'Alice Identity',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Full name'),
      'Alice Cooper',
    );

    // Tap Link existing card
    await tester.tap(find.text('Link existing card'));
    await tester.pumpAndSettle();

    // Dialog opens with existing card
    expect(find.text('Link Payment Card…'), findsOneWidget);
    expect(find.text('Personal Visa Card'), findsOneWidget);

    await tester.tap(find.text('Personal Visa Card'));
    await tester.pumpAndSettle();

    // Linked card chip is shown
    expect(find.text('Personal Visa Card'), findsOneWidget);

    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final idRecord = (await fakeVault.listRecords()).firstWhere(
      (r) => r.title == 'Alice Identity',
    );
    final saved = await fakeVault.getRecord(idRecord.uuid);

    expect(saved.recordType, rust.RecordType.identity);
    expect(saved.identity?.linkedCardUuid, cardUuid);
  });
}
