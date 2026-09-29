import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/features/settings/providers/settings_provider.dart';
import 'package:nexxpass/widgets/vault_favicon.dart';

void main() {
  group('extractDomain', () {
    test('extracts domain from full https URL', () {
      expect(extractDomain('https://github.com/login'), 'github.com');
      expect(extractDomain('https://www.google.com/search?q=test'), 'google.com');
      expect(extractDomain('https://app.slack.com/client'), 'app.slack.com');
    });

    test('extracts domain without scheme', () {
      expect(extractDomain('reddit.com/r/flutterdev'), 'reddit.com');
      expect(extractDomain('www.amazon.com'), 'amazon.com');
    });

    test('extracts domain from title when url is null or empty', () {
      expect(extractDomain(null, title: 'github.com'), 'github.com');
      expect(extractDomain('', title: 'www.netflix.com'), 'netflix.com');
    });

    test('extracts domain from Android package names', () {
      expect(extractDomain(null, title: 'com.spotify.music'), 'spotify.com');
      expect(extractDomain(null, title: 'com.reddit.frontpage'), 'reddit.com');
      expect(extractDomain(null, title: 'com.netflix.mediaclient'), 'netflix.com');
    });

    test('extracts domain from well-known service names', () {
      expect(extractDomain(null, title: 'Spotify'), 'spotify.com');
      expect(extractDomain(null, title: 'GitHub'), 'github.com');
      expect(extractDomain(null, title: 'Discord'), 'discord.com');
    });

    test('returns null for generic strings or empty inputs', () {
      expect(extractDomain(null, title: 'My Bank Account'), isNull);
      expect(extractDomain('', title: 'WiFi Password'), isNull);
      expect(extractDomain(null, title: ''), isNull);
    });
  });

  group('VaultFavicon Widget', () {
    testWidgets('renders monogram avatar when no URL/domain is available',
        (tester) async {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: VaultFavicon(
                url: null,
                title: 'Personal Email',
              ),
            ),
          ),
        ),
      );

      expect(find.text('P'), findsOneWidget);
    });

    testWidgets('renders monogram fallback with question mark when title is empty',
        (tester) async {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: VaultFavicon(
                url: null,
                title: '',
              ),
            ),
          ),
        ),
      );

      expect(find.text('?'), findsOneWidget);
    });

    testWidgets('renders Image when valid domain is provided and icons are enabled',
        (tester) async {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: VaultFavicon(
                url: 'https://github.com',
                title: 'GitHub',
              ),
            ),
          ),
        ),
      );

      expect(find.byType(Image), findsOneWidget);
    });

    testWidgets('renders monogram when websiteIconsEnabled is toggled off',
        (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            websiteIconsEnabledProvider.overrideWith((ref) => PersistedNotifier(false, (_) {})),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: VaultFavicon(
                url: 'https://github.com',
                title: 'GitHub',
              ),
            ),
          ),
        ),
      );

      expect(find.byType(Image), findsNothing);
      expect(find.text('G'), findsOneWidget);
    });
  });
}
