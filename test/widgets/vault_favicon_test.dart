import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/features/settings/providers/settings_provider.dart';
import 'package:nexxpass/services/favicon_cache.dart';
import 'package:nexxpass/widgets/vault_favicon.dart';

/// A real 1×1 PNG, so `Image.file` decodes what the tests pre-seed.
final List<int> _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

void main() {
  group('extractDomain', () {
    test('extracts domain from full https URL', () {
      expect(extractDomain('https://github.com/login'), 'github.com');
      expect(
        extractDomain('https://www.google.com/search?q=test'),
        'google.com',
      );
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
      expect(
        extractDomain(null, title: 'com.netflix.mediaclient'),
        'netflix.com',
      );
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
    late Directory tempDir;
    var fetches = 0;

    setUp(() {
      FaviconCache.instance.reset();
      fetches = 0;
      tempDir = Directory.systemTemp.createTempSync('nexx_favicons');
      FaviconCache.instance.baseDirOverride = tempDir.path;
    });

    tearDown(() {
      FaviconCache.instance.reset();
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    /// Let the background resolve finish: real disk I/O completes during a
    /// real event-loop turn (`runAsync`), and its continuations flush on the
    /// next fake-clock `pump` — so the two must be interleaved.
    Future<void> settle(
      WidgetTester tester,
      bool Function() done, {
      int attempts = 100,
    }) async {
      for (var i = 0; i < attempts && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      await tester.pump();
    }

    Future<void> pumpFavicon(
      WidgetTester tester, {
      String? url,
      required String title,
      bool iconsEnabled = true,
    }) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            websiteIconsEnabledProvider.overrideWith(
              (ref) => PersistedNotifier(iconsEnabled, (_) {}),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: VaultFavicon(url: url, title: title),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('renders monogram avatar when no URL/domain is available', (
      tester,
    ) async {
      await pumpFavicon(tester, title: 'Personal Email');
      expect(find.text('P'), findsOneWidget);
    });

    testWidgets(
      'renders monogram fallback with question mark when title is empty',
      (tester) async {
        await pumpFavicon(tester, title: '');
        expect(find.text('?'), findsOneWidget);
      },
    );

    testWidgets('serves the icon from disk without touching the network', (
      tester,
    ) async {
      // Pre-seed the cache exactly where the cache would put it.
      final file = File(FaviconCache.fileFor(tempDir.path, 'github.com'));
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(_png);
      FaviconCache.instance.fetcher = (domain) async {
        fetches++;
        return null;
      };

      await pumpFavicon(tester, url: 'https://github.com', title: 'GitHub');
      await settle(
        tester,
        () => FaviconCache.instance.cachedPath('github.com') != null,
      );

      expect(find.byType(Image), findsOneWidget);
      expect(fetches, 0, reason: 'a disk hit must never re-download');
    });

    testWidgets('downloads in the background and appears without a refresh', (
      tester,
    ) async {
      FaviconCache.instance.fetcher = (domain) async {
        fetches++;
        return _png;
      };

      await pumpFavicon(tester, url: 'https://github.com', title: 'GitHub');

      // Let the silent download land; the revision listener repaints the
      // widget on its own — the test only advances time, it never re-pumps
      // the tree into existence.
      await settle(
        tester,
        () => FaviconCache.instance.cachedPath('github.com') != null,
      );

      expect(find.byType(Image), findsOneWidget);
      expect(fetches, 1, reason: 'rebuilds must not re-fetch (single flight)');
    });

    testWidgets('a failed download keeps the monogram and is not retried', (
      tester,
    ) async {
      FaviconCache.instance.fetcher = (domain) async {
        fetches++;
        return null; // offline / 404 …
      };

      await pumpFavicon(tester, url: 'https://github.com', title: 'GitHub');
      await settle(tester, () => fetches >= 1);
      expect(find.byType(Image), findsNothing);
      expect(find.text('G'), findsOneWidget);

      // Another request for the same domain in this session is a no-op…
      FaviconCache.instance.request('github.com');
      await settle(tester, () => false, attempts: 5);
      expect(fetches, 1);

      // …until a list reload (warm) retries it.
      FaviconCache.instance.warm(const ['github.com']);
      await settle(tester, () => fetches >= 2);
      expect(fetches, 2);
    });

    testWidgets('renders monogram when websiteIconsEnabled is toggled off', (
      tester,
    ) async {
      FaviconCache.instance.fetcher = (domain) async {
        fetches++;
        return _png;
      };

      await pumpFavicon(
        tester,
        url: 'https://github.com',
        title: 'GitHub',
        iconsEnabled: false,
      );
      await tester.pump();

      expect(find.byType(Image), findsNothing);
      expect(find.text('G'), findsOneWidget);
      expect(fetches, 0, reason: 'icons off must not download anything');
    });
  });

  group('FaviconCache file naming', () {
    test('hashes the domain so the file name leaks no site names', () {
      final path = FaviconCache.fileFor('/base', 'github.com');
      expect(path, startsWith('/base/favicons/'));
      expect(path.endsWith('.png'), isTrue);
      expect(
        path.contains('github'),
        isFalse,
        reason: 'the domain must not appear in the file name',
      );

      // Deterministic across launches, distinct per domain.
      expect(
        FaviconCache.fileFor('/base', 'github.com'),
        FaviconCache.fileFor('/base', 'github.com'),
      );
      expect(
        FaviconCache.fileFor('/base', 'github.com'),
        isNot(FaviconCache.fileFor('/base', 'gitlab.com')),
      );
    });
  });
}
