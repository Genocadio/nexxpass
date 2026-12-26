import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/features/autofill/autofill_bridge.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/vault_service_fake.dart';

/// What the Android service is told about a site: blocked sites get nothing,
/// a plain-http page's save prompt warns, and a save that would be refused
/// is never offered.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SettingsStore.captureBlacklist = const [];
    SettingsStore.allowInsecureCaptures = false;
    final vault = FakeVaultService(hasVault: true);
    VaultService.instance = vault;
    await vault.unlockVault(Uint8List.fromList(utf8.encode('testpassword123')));
  });
  tearDown(() {
    SettingsStore.captureBlacklist = const [];
    SettingsStore.allowInsecureCaptures = false;
  });

  Map<String, Object?> policy(
    String domain, {
    String pkg = '',
    String scheme = 'https',
  }) => autofillSitePolicy(domain: domain, package: pkg, scheme: scheme);

  test('an https site may be filled and saved', () {
    expect(policy('bank.example'), {
      'blocked': false,
      'insecure': false,
      'saveAllowed': true,
    });
  });

  test('a blocked site, its subdomains and a blocked app are blocked', () {
    SettingsStore.captureBlacklist = ['bank.example', 'com.bank.app'];
    expect(policy('bank.example')['blocked'], isTrue);
    expect(policy('login.bank.example')['blocked'], isTrue);
    expect(policy('', pkg: 'com.bank.app', scheme: '')['blocked'], isTrue);
    expect(
      policy('', pkg: 'android://AbCd@com.bank.app', scheme: '')['blocked'],
      isTrue,
      reason: 'a package sent with its certificate',
    );
    expect(policy('bank.example')['saveAllowed'], isFalse);
    expect(policy('otherbank.example')['blocked'], isFalse);
  });

  test('a plain-http page warns, and saves only when http captures are on', () {
    expect(policy('router.example', scheme: 'http'), {
      'blocked': false,
      'insecure': true,
      'saveAllowed': false,
    });
    SettingsStore.allowInsecureCaptures = true;
    expect(policy('router.example', scheme: 'http')['saveAllowed'], isTrue);
    expect(policy('localhost', scheme: 'http')['insecure'], isFalse);
  });

  test('a blocked site is answered with no records, locked or not', () async {
    SettingsStore.captureBlacklist = ['bank.example'];
    final out = await recordsForPackageForTest({
      'domain': 'bank.example',
      'package': 'com.android.chrome',
      'scheme': 'https',
    });
    expect(out['records'], isEmpty);
    expect(out['blocked'], isTrue);
  });

  test('a save prompt\'s Never blocks the site through the bridge', () async {
    registerAutofillBridgeHandler();
    const codec = StandardMethodCodec();
    final reply = await TestDefaultBinaryMessengerBinding
        .instance
        .defaultBinaryMessenger
        .handlePlatformMessage(
          kAutofillBridgeChannel.name,
          codec.encodeMethodCall(
            const MethodCall('blockCaptureSite', {
              'site': 'https://www.Bank.example/login',
            }),
          ),
          (_) {},
        );
    expect(codec.decodeEnvelope(reply!), 'bank.example');
    expect(SettingsStore.captureBlacklist, ['bank.example']);
  });

  group('blocklist entries', () {
    String n(String raw) => SettingsStore.normalizeBlacklistEntry(raw);

    test('are cleaned to a bare host', () {
      expect(n('example.com:8080'), 'example.com');
      expect(n('https://example.com:8443/login'), 'example.com');
      expect(n('*.example.com'), 'example.com');
      expect(n('example.com.'), 'example.com');
      expect(n('  WWW.Example.com/path '), 'example.com');
      expect(n('[::1]:8080'), '::1');
      expect(n('fe80::1'), 'fe80::1');
      expect(n('com.bank.app'), 'com.bank.app');
      expect(n('*.'), '');
    });

    test('changes reach anyone following them', () {
      final seen = <List<String>>[];
      void listener() => seen.add(SettingsStore.captureBlacklistChanges.value);
      SettingsStore.captureBlacklistChanges.addListener(listener);
      addTearDown(
        () => SettingsStore.captureBlacklistChanges.removeListener(listener),
      );
      expect(SettingsStore.blockCaptureSite('shop.example'), isTrue);
      expect(SettingsStore.blockCaptureSite('  '), isFalse);
      expect(seen.last, ['shop.example']);
    });
  });
}
