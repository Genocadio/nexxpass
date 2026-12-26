import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust_api.dart' as rust;
import 'package:nexxpass/features/vault/providers/vault_provider.dart';
import 'package:nexxpass/features/vault/screens/record_detail_screen.dart';
import 'package:nexxpass/services/sync/sync_engine.dart';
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

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      return null;
    });
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.nexxserve.nexxpass/platform'),
      (call) async {
        return null;
      },
    );
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
  });

  Future<void> pumpDetail(
    WidgetTester tester,
    String uuid, {
    List<rust.RecordListItem> initialRecords = const [],
  }) async {
    tester.view.physicalSize = const Size(1000, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [recordsProvider.overrideWith((ref) => initialRecords)],
        child: MaterialApp(home: RecordDetailScreen(uuid: uuid)),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('floating header has Back, Favorite, Edit, and Delete buttons', (
    tester,
  ) async {
    final uuid = await fakeVault.addRecord(
      rust.NewRecord(
        title: 'GitHub',
        username: 'ada',
        password: 'password123',
        recordType: rust.RecordType.login,
        tags: const [],
        uris: const [],
      ),
    );

    await pumpDetail(tester, uuid);

    expect(find.byTooltip('Back'), findsOneWidget);
    expect(find.byTooltip('Add to favorites'), findsOneWidget);
    expect(find.byTooltip('Edit'), findsOneWidget);
    expect(find.byTooltip('Delete'), findsOneWidget);
    expect(find.byType(BackdropFilter), findsWidgets);
  });

  testWidgets('single entry email and phone do not show favorite star icons', (
    tester,
  ) async {
    final uuid = await fakeVault.addRecord(
      rust.NewRecord(
        title: 'Ada Lovelace',
        username: '',
        password: '',
        recordType: rust.RecordType.identity,
        tags: const [],
        uris: const [],
        identity: const rust.IdentityData(
          prefix: 'Ms',
          givenName: 'Ada',
          middleName: '',
          familyName: 'Lovelace',
          fullName: 'Ada Lovelace',
          email: 'ada@example.com',
          phone: '+1234567890',
          company: '',
          fullAddress: '',
          streetAddress: '',
          extendedAddress: '',
          locality: '',
          region: '',
          postalCode: '',
          country: '',
          ssn: '',
          passportNumber: '',
          licenseNumber: '',
          passportExpiryDate: '',
          licenseExpiryDate: '',
          emails: ['ada@example.com'],
          phones: ['+1234567890'],
        ),
      ),
    );

    await pumpDetail(tester, uuid);

    expect(find.text('Email'), findsOneWidget);
    expect(find.text('Phone'), findsOneWidget);
    // Neither should have Default suffix or star icon because there is only 1 entry
    expect(find.text('Email (Default)'), findsNothing);
    expect(find.text('Phone (Default)'), findsNothing);
    expect(
      find.descendant(
        of: find.ancestor(
          of: find.text('ada@example.com'),
          matching: find.byType(Card),
        ),
        matching: find.byIcon(Icons.star_rounded),
      ),
      findsNothing,
    );
  });

  testWidgets(
    'multi-entry emails and phones show favorite star icon on the default entry only',
    (tester) async {
      final uuid = await fakeVault.addRecord(
        rust.NewRecord(
          title: 'Ada Lovelace',
          username: '',
          password: '',
          recordType: rust.RecordType.identity,
          tags: const [],
          uris: const [],
          identity: const rust.IdentityData(
            prefix: 'Ms',
            givenName: 'Ada',
            middleName: '',
            familyName: 'Lovelace',
            fullName: 'Ada Lovelace',
            email: 'ada@primary.com',
            phone: '+1111111111',
            company: '',
            fullAddress: '',
            streetAddress: '',
            extendedAddress: '',
            locality: '',
            region: '',
            postalCode: '',
            country: '',
            ssn: '',
            passportNumber: '',
            licenseNumber: '',
            passportExpiryDate: '',
            licenseExpiryDate: '',
            emails: ['ada@primary.com', 'ada@secondary.com'],
            phones: ['+1111111111', '+2222222222'],
          ),
        ),
      );

      await pumpDetail(tester, uuid);

      // Default email and phone show (Default) and favorite star icon
      expect(find.text('Email (Default)'), findsOneWidget);
      expect(find.text('Phone (Default)'), findsOneWidget);
      expect(find.text('Email'), findsOneWidget);
      expect(find.text('Phone'), findsOneWidget);

      final primaryEmailCard = find.ancestor(
        of: find.text('ada@primary.com'),
        matching: find.byType(Card),
      );
      expect(
        find.descendant(
          of: primaryEmailCard,
          matching: find.byIcon(Icons.star_rounded),
        ),
        findsOneWidget,
      );

      final secondaryEmailCard = find.ancestor(
        of: find.text('ada@secondary.com'),
        matching: find.byType(Card),
      );
      expect(
        find.descendant(
          of: secondaryEmailCard,
          matching: find.byIcon(Icons.star_rounded),
        ),
        findsNothing,
      );
    },
  );

  testWidgets('single card in vault does not show favorite star on card tile', (
    tester,
  ) async {
    final cardRecord = rust.NewRecord(
      title: 'Visa Debit',
      username: '',
      password: '',
      recordType: rust.RecordType.card,
      tags: const ['fav'],
      uris: const [],
      card: const rust.CardData(
        cardholderName: 'Ada Lovelace',
        brand: 'Visa',
        number: '4111111111111111',
        expMonth: 12,
        expYear: 2028,
        code: '123',
      ),
    );

    final uuid = await fakeVault.addRecord(cardRecord);

    await pumpDetail(
      tester,
      uuid,
      initialRecords: [
        const rust.RecordListItem(
          uuid: 'card-1',
          title: 'Visa Debit',
          username: '',
          updatedAt: 1000,
          recordType: 'card',
          hasTotp: false,
          attachmentCount: 0,
        ),
      ],
    );

    final cardTileSingle = find.ancestor(
      of: find.text('Payment Card Details'),
      matching: find.byType(Card),
    );
    expect(
      find.descendant(
        of: cardTileSingle,
        matching: find.byIcon(Icons.star_rounded),
      ),
      findsNothing,
    );
  });

  testWidgets(
    'multiple cards in vault show favorite star on the favorite card',
    (tester) async {
      final cardRecord = rust.NewRecord(
        title: 'Visa Debit',
        username: '',
        password: '',
        recordType: rust.RecordType.card,
        tags: const ['fav'],
        uris: const [],
        card: const rust.CardData(
          cardholderName: 'Ada Lovelace',
          brand: 'Visa',
          number: '4111111111111111',
          expMonth: 12,
          expYear: 2028,
          code: '123',
        ),
      );

      final uuid = await fakeVault.addRecord(cardRecord);

      await pumpDetail(
        tester,
        uuid,
        initialRecords: [
          const rust.RecordListItem(
            uuid: 'card-1',
            title: 'Visa Debit',
            username: '',
            updatedAt: 1000,
            recordType: 'card',
            hasTotp: false,
            attachmentCount: 0,
          ),
          const rust.RecordListItem(
            uuid: 'card-2',
            title: 'Mastercard',
            username: '',
            updatedAt: 1000,
            recordType: 'card',
            hasTotp: false,
            attachmentCount: 0,
          ),
        ],
      );

      final cardTileMulti = find.ancestor(
        of: find.text('Payment Card Details'),
        matching: find.byType(Card),
      );
      expect(
        find.descendant(
          of: cardTileMulti,
          matching: find.byIcon(Icons.star_rounded),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets('an open record follows changes a sync brings in', (
    tester,
  ) async {
    final uuid = await fakeVault.addRecord(
      rust.NewRecord(
        title: 'GitHub',
        username: 'ada',
        password: 'password123',
        recordType: rust.RecordType.login,
        tags: const [],
        uris: const [],
      ),
    );
    await pumpDetail(tester, uuid);
    expect(find.byTooltip('Add to favorites'), findsOneWidget);

    // Another device stars it; a pull lands the change.
    await fakeVault.updateRecordTags(uuid, const [favoriteTag]);
    SyncEngine.instance.syncRevisionNotifier.value++;
    await tester.pumpAndSettle();
    expect(find.byTooltip('Remove from favorites'), findsOneWidget);

    // And back: unstarred elsewhere, unstarred here.
    await fakeVault.updateRecordTags(uuid, const []);
    SyncEngine.instance.syncRevisionNotifier.value++;
    await tester.pumpAndSettle();
    expect(find.byTooltip('Add to favorites'), findsOneWidget);
  });
}
