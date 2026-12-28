import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/features/cli_agent/cli_agent_settings_screen.dart';
import 'package:nexxpass/features/cli_agent/nxp_installer.dart';

import '../../helpers/fake_nxp_installer.dart';

void main() {
  // The install section shows only when the bundled nxp exists.
  late Directory dir;
  late String nxp;
  setUp(() {
    SettingsStore.cliAgentEnabled = true;
    dir = Directory.systemTemp.createTempSync('nxp_install_test');
    nxp = '${dir.path}/nxp';
    File(nxp).writeAsStringSync('');
  });
  tearDown(() {
    SettingsStore.cliAgentEnabled = false;
    dir.deleteSync(recursive: true);
  });

  Future<void> pump(WidgetTester tester, FakeNxpInstaller installer) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: CliAgentSettingsScreen(nxpPath: nxp, installer: installer),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a free slot installs nxp in one click', (tester) async {
    await pump(tester, const FakeNxpInstaller(NxpLinkState.absent));
    expect(find.text('Install nxp'), findsOneWidget);
    // The PATH line is always offered.
    expect(find.textContaining(r'export PATH="$HOME/.local/bin'), findsOne);

    await tester.tap(find.byKey(const Key('nxp_install')));
    await tester.pump();
    expect(find.byKey(const Key('nxp_installed')), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 5));
  });

  testWidgets('a link to another copy of NexxPass offers Repair', (
    tester,
  ) async {
    await pump(tester, const FakeNxpInstaller(NxpLinkState.stale));
    expect(find.text('Repair'), findsOneWidget);
  });

  testWidgets('someone else\'s file is never replaced', (tester) async {
    await pump(tester, const FakeNxpInstaller(NxpLinkState.foreign));
    expect(find.byKey(const Key('nxp_install')), findsNothing);
    expect(find.textContaining('leaves it alone'), findsOneWidget);
    // No command to run over it either.
    expect(find.textContaining('ln -s'), findsNothing);
  });

  testWidgets('without ~/.local/bin, the command does it by hand', (
    tester,
  ) async {
    await pump(tester, const FakeNxpInstaller(NxpLinkState.noFolder));
    expect(find.byKey(const Key('nxp_install')), findsNothing);
    expect(find.textContaining('mkdir -p ~/.local/bin && ln -s'), findsOne);
  });

  testWidgets('a translocated app asks to be moved first', (tester) async {
    await pump(
      tester,
      const FakeNxpInstaller(NxpLinkState.absent, translocated: true),
    );
    expect(find.byKey(const Key('nxp_install')), findsNothing);
    expect(find.textContaining('Applications folder'), findsOneWidget);
    expect(find.textContaining('ln -s'), findsNothing);
  });

  testWidgets('an installed nxp uninstalls in one click', (tester) async {
    await pump(tester, const FakeNxpInstaller(NxpLinkState.installed));
    await tester.tap(find.byKey(const Key('nxp_uninstall')));
    await tester.pump();
    expect(find.text('Install nxp'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 5));
  });

  testWidgets('a link to another copy can be uninstalled too', (tester) async {
    await pump(tester, const FakeNxpInstaller(NxpLinkState.stale));
    expect(find.byKey(const Key('nxp_uninstall')), findsOneWidget);
  });

  testWidgets('someone else\'s file offers no uninstall', (tester) async {
    await pump(tester, const FakeNxpInstaller(NxpLinkState.foreign));
    expect(find.byKey(const Key('nxp_uninstall')), findsNothing);
  });
}
