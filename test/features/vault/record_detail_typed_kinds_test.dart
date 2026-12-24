import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/vault/screens/record_detail_screen.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/vault_service_fake.dart';

/// The detail screen's read views for the non-login record kinds.
///
/// Before these existed, every one of these kinds fell through to the login
/// layout: the reader got an empty Username and Password pair and no way to see
/// the secret the record actually holds. Each test therefore asserts two
/// things — the fields that *should* be there, and the absence of the
/// login-shaped ones.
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
      if (call.method == 'Clipboard.setData') return null;
      if (call.method == 'Clipboard.getData') return null;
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

  Future<void> openNew(WidgetTester tester, rust.NewRecord record) async {
    // These read views are long: a database credential alone carries a dozen
    // tiles. The default 600px-wide test viewport would leave the later ones
    // unbuilt, so a `findsOneWidget` would fail on a field that is in fact
    // rendered on a real device.
    tester.view.physicalSize = const Size(1000, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final uuid = await fakeVault.addRecord(record);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(home: RecordDetailScreen(uuid: uuid)),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The card wearing [label] as its title, so a test can reach the one reveal
  /// toggle that belongs to that field rather than the first one on screen.
  Finder cardFor(String label) =>
      find.ancestor(of: find.text(label), matching: find.byType(Card));

  Future<void> reveal(WidgetTester tester, String label) async {
    await tester.tap(
      find.descendant(
        of: cardFor(label),
        matching: find.byIcon(Icons.visibility),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a secure note reads as its body, never as a login', (
    tester,
  ) async {
    await openNew(
      tester,
      rust.NewRecord(
        title: 'Recovery codes',
        username: '',
        password: '',
        uris: const [],
        notes: 'Kept offline',
        recordType: rust.RecordType.secureNote,
        secureNote: const rust.SecureNoteData(
          body: 'AAAA-BBBB\nCCCC-DDDD',
          format: 'plaintext',
        ),
      ),
    );

    expect(find.text('Note'), findsOneWidget);
    expect(find.text('AAAA-BBBB\nCCCC-DDDD'), findsOneWidget);
    expect(find.text('Kept offline'), findsOneWidget);
    expect(find.text('Username'), findsNothing);
    expect(find.text('Password'), findsNothing);
  });

  testWidgets('a Wi-Fi record shows its network fields and masks the PSK', (
    tester,
  ) async {
    await openNew(
      tester,
      rust.NewRecord(
        title: 'Home Wi-Fi',
        username: '',
        password: '',
        uris: const [],
        recordType: rust.RecordType.wifi,
        wifi: const rust.WifiData(
          ssid: 'nexx-guest',
          security: 'WPA2',
          password: 'hunter2',
          hidden: true,
          eapMethod: 'PEAP',
          identity: 'ada@example.com',
        ),
      ),
    );

    expect(find.text('Network name (SSID)'), findsOneWidget);
    expect(find.text('nexx-guest'), findsOneWidget);
    expect(find.text('WPA2'), findsOneWidget);
    expect(find.text('Hidden network'), findsOneWidget);
    expect(find.text('PEAP'), findsOneWidget);
    expect(find.text('ada@example.com'), findsOneWidget);

    // The PSK is a secret, so it is masked until asked for.
    expect(find.text('Wi-Fi password'), findsOneWidget);
    expect(find.text('hunter2'), findsNothing);
    await reveal(tester, 'Wi-Fi password');
    expect(find.text('hunter2'), findsOneWidget);

    expect(find.text('Username'), findsNothing);
  });

  testWidgets(
    'an SSH key shows its facts and reveals its secrets one at a time',
    (tester) async {
      await openNew(
        tester,
        rust.NewRecord(
          title: 'Deploy key',
          username: '',
          password: '',
          uris: const [],
          recordType: rust.RecordType.sshKey,
          sshKey: const rust.SshKeyData(
            privateKey:
                '-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaA==\n'
                '-----END OPENSSH PRIVATE KEY-----',
            publicKey: 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5 deploy@host',
            fingerprint: 'SHA256:abc123',
            keyType: 'ed25519',
            comment: 'deploy@host',
            passphrase: 'keypass',
          ),
        ),
      );

      expect(find.text('SHA256:abc123'), findsOneWidget);
      expect(find.text('ed25519'), findsOneWidget);
      expect(
        find.text('ssh-ed25519 AAAAC3NzaC1lZDI1NTE5 deploy@host'),
        findsOneWidget,
      );
      expect(find.text('deploy@host'), findsOneWidget);

      // Two secrets, both masked, neither leaked.
      expect(find.text('Private key'), findsOneWidget);
      expect(find.text('Key passphrase'), findsOneWidget);
      expect(find.text('••••••••••••'), findsNWidgets(2));
      expect(find.textContaining('BEGIN OPENSSH'), findsNothing);
      expect(find.text('keypass'), findsNothing);

      await reveal(tester, 'Private key');
      expect(find.textContaining('BEGIN OPENSSH'), findsOneWidget);
      // Revealing one secret must not reveal the other.
      expect(find.text('keypass'), findsNothing);
    },
  );

  testWidgets('a database credential shows its connection fields', (
    tester,
  ) async {
    await openNew(
      tester,
      rust.NewRecord(
        title: 'Analytics',
        username: '',
        password: '',
        uris: const [],
        recordType: rust.RecordType.database,
        database: rust.DatabaseData(
          engine: 'postgres',
          host: 'db.internal',
          port: 5432,
          database: 'analytics',
          username: 'reporting',
          password: 'db-secret',
          sslMode: 'require',
          connectionString:
              'postgres://reporting:db-secret@db.internal/analytics',
          options: const [
            rust.CustomField(
              name: 'Role',
              value: 'read-only',
              fieldType: 'text',
              sortOrder: 0,
            ),
          ],
        ),
      ),
    );

    expect(find.text('Engine'), findsOneWidget);
    expect(find.text('postgres'), findsOneWidget);
    expect(find.text('db.internal'), findsOneWidget);
    expect(find.text('5432'), findsOneWidget);
    expect(find.text('analytics'), findsOneWidget);
    expect(find.text('reporting'), findsOneWidget);
    expect(find.text('Role'), findsOneWidget);
    expect(find.text('read-only'), findsOneWidget);

    // The password and the connection string that embeds it are both masked.
    expect(find.text('db-secret'), findsNothing);
    expect(find.textContaining('postgres://'), findsNothing);
    expect(find.text('••••••••••••'), findsNWidgets(2));

    // No "Username"-is-absent assertion here: a database credential
    // legitimately has a username field of its own, so that label is expected
    // rather than a symptom of the old login fallback.
  });

  testWidgets('an API credential shows its auth shape and masks every secret', (
    tester,
  ) async {
    final expiry = DateTime(2030, 1, 4, 12);
    await openNew(
      tester,
      rust.NewRecord(
        title: 'GitHub bot',
        username: '',
        password: '',
        uris: const [],
        recordType: rust.RecordType.apiCredential,
        apiCredential: rust.ApiCredentialData(
          authType: 'bearer',
          baseUrl: 'https://api.github.com',
          token: 'ghp_secret',
          clientId: 'client-123',
          clientSecret: 'shh-secret',
          scopes: const ['repo', 'read:org'],
          // Deliberately not the base URL: two fields sharing one value would
          // make `findsOneWidget` below ambiguous.
          audience: 'github-api',
          tokenUrl: 'https://github.com/login/oauth/access_token',
          expiresAt: expiry.millisecondsSinceEpoch ~/ 1000,
        ),
      ),
    );

    expect(find.text('Auth type'), findsOneWidget);
    expect(find.text('bearer'), findsOneWidget);
    expect(find.text('https://api.github.com'), findsOneWidget);
    expect(find.text('github-api'), findsOneWidget);
    expect(find.text('client-123'), findsOneWidget);
    expect(find.text('repo, read:org'), findsOneWidget);
    expect(
      find.text('https://github.com/login/oauth/access_token'),
      findsOneWidget,
    );
    expect(find.text('Jan 4, 2030'), findsOneWidget);

    expect(find.text('Token'), findsOneWidget);
    expect(find.text('Client secret'), findsOneWidget);
    expect(find.text('ghp_secret'), findsNothing);
    expect(find.text('shh-secret'), findsNothing);
    expect(find.text('••••••••••••'), findsNWidgets(2));

    await reveal(tester, 'Token');
    expect(find.text('ghp_secret'), findsOneWidget);
    expect(find.text('shh-secret'), findsNothing);
  });

  testWidgets(
    'custom fields, security answers and old passwords are readable',
    (tester) async {
      final changed = DateTime(2029, 3, 7, 12);
      await openNew(
        tester,
        rust.NewRecord(
          title: 'Router',
          username: '',
          password: '',
          uris: const [],
          recordType: rust.RecordType.secureNote,
          secureNote: const rust.SecureNoteData(
            body: 'admin console',
            format: 'plaintext',
          ),
          customFields: const [
            rust.CustomField(
              name: 'LAN IP',
              value: '192.168.1.1',
              fieldType: 'text',
              sortOrder: 0,
            ),
            rust.CustomField(
              name: 'Recovery PIN',
              value: '4821',
              fieldType: 'secret',
              sortOrder: 1,
            ),
          ],
          securityQuestions: const [
            rust.SecurityQuestion(question: 'First pet', answer: 'Rex'),
          ],
          passwordHistory: [
            rust.PasswordHistoryEntry(
              password: 'old-password',
              changedAt: changed.millisecondsSinceEpoch ~/ 1000,
            ),
          ],
        ),
      );

      // A plain custom field is readable as-is…
      expect(find.text('LAN IP'), findsOneWidget);
      expect(find.text('192.168.1.1'), findsOneWidget);

      // …while a secret one, a security answer and an old password are masked.
      expect(find.text('Recovery PIN'), findsOneWidget);
      expect(find.text('4821'), findsNothing);
      expect(find.text('First pet'), findsOneWidget);
      expect(find.text('Rex'), findsNothing);
      expect(
        find.textContaining('Previous password · Mar 7, 2029'),
        findsOneWidget,
      );
      expect(find.text('old-password'), findsNothing);

      await reveal(tester, 'First pet');
      expect(find.text('Rex'), findsOneWidget);
      expect(find.text('4821'), findsNothing);
    },
  );
}
