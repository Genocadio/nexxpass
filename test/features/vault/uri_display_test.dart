import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/features/vault/providers/vault_provider.dart';

void main() {
  test('a certificate-pinned app entry shows the app, not the digest', () {
    final info = formatUriDisplay(
      'android://lLle17nEn4h76H3HDePN8XVHi9ciI9y5ZCN6Uj9sy0s=@com.bank.app',
    );
    expect(info.label, 'Verified app');
    expect(info.isAndroidApp, isTrue);
    expect(info.display, isNot(contains('=')));
    expect(info.display, formatUriDisplay('androidapp://com.bank.app').display);
  });

  test('a bare package entry is a plain app', () {
    expect(formatUriDisplay('androidapp://com.bank.app').label, 'App');
  });
}
