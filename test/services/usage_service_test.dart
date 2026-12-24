import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/services/usage_service.dart';
import 'package:nexxpass/services/vault_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/vault_service_fake.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeVaultService vault;
  late UsageService usage;
  var clock = DateTime(2026, 12, 1, 12);

  Future<void> unlock() =>
      vault.unlockVault(Uint8List.fromList(utf8.encode('testpassword123')));

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SettingsStore.init();
    vault = FakeVaultService(hasVault: true);
    VaultService.instance = vault;
    usage = UsageService.forTest();
    clock = DateTime(2026, 12, 1, 12);
    usage.clock = () => clock;
    UsageService.instance = usage;
    await unlock();
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
    UsageService.instance = UsageService.forTest();
  });

  test('a use is written to the vault with the site, cleaned', () async {
    await usage.recordUse('a', host: 'https://Mail.Example.com/login?x=1');
    await usage.recordUse('b', host: 'shop.example.org');
    await usage.recordUse('c');
    expect(vault.usageCalls, [
      ('a', 'mail.example.com'),
      ('b', 'shop.example.org'),
      ('c', null),
    ]);
    final stats = await usage.stats();
    expect(stats['a']!.lastHost, 'mail.example.com');
    expect(stats['c']!.lastHost, '');
  });

  test('locked: nothing is noted or read', () async {
    await vault.lockVault();
    usage.reset();
    await usage.recordUse('a', host: 'x.com');
    expect(vault.usageCalls, isEmpty);
    expect(await usage.stats(), isEmpty);
  });

  test('switched off: nothing is noted or read', () async {
    SettingsStore.trackUsage = false;
    await usage.recordUse('a', host: 'x.com');
    expect(vault.usageCalls, isEmpty);
    expect(await usage.stats(), isEmpty);
    SettingsStore.trackUsage = true;
    expect(SettingsStore.trackUsage, isTrue);
  });

  test('the snapshot follows new uses without re-reading', () async {
    vault.usageBook['a'] = const rust.RecordUsage(
      uuid: 'a',
      lastUsedAt: 0,
      lastHost: '',
      useCount: 3,
      score: 3,
    );
    expect((await usage.stats())['a']!.useCount, 3);

    vault.usageBook.clear(); // the next reads must come from memory
    await usage.recordUse('b', host: 'b.com');
    await usage.recordUse('a', host: 'a.com');
    final stats = await usage.stats();
    expect(stats['a']!.useCount, 4);
    expect(stats['a']!.scoreOn(clock), closeTo(4, 1e-9));
    expect(stats['a']!.lastHost, 'a.com');
    expect(stats['b']!.useCount, 1);
  });

  test('uses within a minute count once; later ones add up', () async {
    await usage.stats(); // load the (empty) snapshot
    await usage.recordUse('a');
    clock = clock.add(const Duration(seconds: 30));
    await usage.recordUse('a', host: 'a.com');
    var a = (await usage.stats())['a']!;
    expect(a.useCount, 1);
    expect(a.scoreOn(clock), closeTo(1, 1e-4), reason: 'not 2: counted once');
    expect(a.lastHost, 'a.com');

    clock = clock.add(const Duration(seconds: 31));
    await usage.recordUse('a');
    a = (await usage.stats())['a']!;
    expect(a.useCount, 2);
    expect(a.lastHost, 'a.com', reason: 'a use without a site keeps it');
  });

  test('scores halve every 30 days', () async {
    await usage.stats();
    await usage.recordUse('a');
    final a = (await usage.stats())['a']!;
    expect(a.scoreOn(clock.add(const Duration(days: 30))), closeTo(0.5, 1e-9));
    expect(a.scoreOn(clock.add(const Duration(days: 60))), closeTo(0.25, 1e-9));
    expect(
      a.scoreOn(clock.subtract(const Duration(days: 5))),
      1,
      reason: 'a clock set back never raises a score',
    );
  });

  test('most used and recently used', () async {
    await usage.stats();
    // "old": used 10 times two months ago. "new": twice this week. "last":
    // once, just now.
    final start = clock;
    clock = start.subtract(const Duration(days: 60));
    for (var i = 0; i < 10; i++) {
      clock = clock.add(const Duration(hours: 1));
      await usage.recordUse('old');
    }
    clock = start.subtract(const Duration(days: 3));
    await usage.recordUse('new');
    clock = start.subtract(const Duration(days: 1));
    await usage.recordUse('new');
    clock = start;
    await usage.recordUse('last');

    // 10 uses at a quarter weight (2.5) still beat 2 recent ones (≈1.9)...
    expect(await usage.mostUsed(), ['old', 'new', 'last']);
    // ...but "recently used" is plain order of last use.
    expect(await usage.recentlyUsed(), ['last', 'new', 'old']);
    expect(await usage.mostUsed(limit: 1), ['old']);
  });

  test('reset drops memory only; clear forgets everything', () async {
    await usage.recordUse('a');
    usage.reset();
    expect((await usage.stats()).keys, [
      'a',
    ], reason: 'read back from the vault');

    await usage.clear();
    expect(await usage.stats(), isEmpty);
    expect(vault.usageBook, isEmpty);
  });

  test('prune keeps only live items', () async {
    await usage.recordUse('a');
    await usage.recordUse('b');
    await usage.stats();
    await usage.prune(['b']);
    expect((await usage.stats()).keys, ['b']);
    expect(vault.usageBook.keys, ['b']);
  });

  test('a failing vault never breaks the caller', () async {
    final failing = _FailingVault();
    VaultService.instance = failing;
    await failing.unlockVault(
      Uint8List.fromList(utf8.encode('testpassword123')),
    );
    await usage.recordUse('a');
    expect(await usage.stats(), isEmpty);
  });
}

class _FailingVault extends FakeVaultService {
  _FailingVault() : super(hasVault: true);

  @override
  Future<void> recordUsage(String uuid, {String? host}) async =>
      throw StateError('disk full');

  @override
  Future<List<rust.RecordUsage>> listUsage() async =>
      throw StateError('disk full');
}
