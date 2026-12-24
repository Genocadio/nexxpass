import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexxpass/features/onboarding/screens/initial_sync_screen.dart';
import 'package:nexxpass/services/sync/sync_engine.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/vault_service_fake.dart';

void main() {
  setUp(() async {
    final fake = FakeVaultService(hasVault: true);
    await fake.unlockVault(Uint8List.fromList('testpassword123'.codeUnits));
    VaultService.instance = fake;
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
  });

  Widget buildApp(Future<SyncState> Function() runner) {
    final router = GoRouter(
      initialLocation: '/initial-sync',
      routes: [
        GoRoute(
          path: '/initial-sync',
          builder: (_, _) => InitialSyncScreen(syncRunner: runner),
        ),
        GoRoute(
          path: '/vault',
          builder: (_, _) => const Scaffold(body: Text('Vault Home')),
        ),
      ],
    );
    return ProviderScope(child: MaterialApp.router(routerConfig: router));
  }

  testWidgets(
    'shows animated indeterminate progress bar (no counts) and transitions to vault',
    (tester) async {
      final completer = Completer<SyncState>();

      await tester.pumpWidget(buildApp(() => completer.future));
      await tester.pump();

      expect(find.text('Syncing your vault'), findsOneWidget);
      final bar = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(bar.value, isNull); // Indeterminate, no counts.
      expect(find.text('Vault Home'), findsNothing);

      completer.complete(SyncState.idle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Vault ready'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.text('Vault Home'), findsOneWidget);
    },
  );

  testWidgets(
    'offers Retry Sync and Continue to Vault when sync fails, without overflow',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 420));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      var attempt = 0;
      await tester.pumpWidget(
        buildApp(() async {
          attempt++;
          return attempt == 1 ? SyncState.offline : SyncState.idle;
        }),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(tester.takeException(), isNull);
      expect(find.text('Sync paused'), findsOneWidget);
      expect(find.text('Retry Sync'), findsOneWidget);
      expect(find.text('Continue to Vault'), findsOneWidget);

      await tester.ensureVisible(find.text('Retry Sync'));
      await tester.pump();
      await tester.tap(find.text('Retry Sync'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpAndSettle();

      expect(find.text('Vault Home'), findsOneWidget);
    },
  );
}
