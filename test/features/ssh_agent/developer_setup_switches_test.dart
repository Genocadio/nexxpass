import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/core/rust_api.dart' as rust;
import 'package:nexxpass/features/cli_agent/cli_agent_settings_screen.dart';
import 'package:nexxpass/features/cli_agent/nxp_installer.dart';
import 'package:nexxpass/features/developer_setup/developer_setup.dart';
import 'package:nexxpass/features/ssh_agent/ssh_agent_service.dart';
import 'package:nexxpass/features/ssh_agent/ssh_agent_settings_screen.dart';
import 'package:nexxpass/widgets/app_switch.dart';

import '../../helpers/fake_developer_setup.dart';
import '../../helpers/fake_nxp_installer.dart';

const _pub = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIA work';

class _Core implements SshAgentCore {
  _Core({this.withKey = true});
  final bool withKey;

  @override
  Future<List<rust.SshAgentKey>> listKeys() async => [
    if (withKey)
      rust.SshAgentKey(
        recordUuid: 'k1',
        title: 'Work laptop',
        algorithm: 'ssh-ed25519',
        fingerprint: 'SHA256:x',
        publicKey: _pub,
        keyBlob: Uint8List.fromList(const [1]),
        usable: true,
        problem: '',
      ),
  ];

  @override
  Future<rust.SshAgentRequest> parse(Uint8List message) =>
      throw UnimplementedError();

  @override
  Future<Uint8List> identitiesAnswer(List<rust.SshAgentKey> keys) =>
      throw UnimplementedError();

  @override
  Future<Uint8List> sign(
    String recordUuid,
    Uint8List keyBlob,
    Uint8List data,
  ) => throw UnimplementedError();
}

void main() {
  // The agents' native sides answer nothing here, as on a Mac without them.
  const channels = [
    MethodChannel('com.nexxserve.nexxpass/ssh_agent'),
    MethodChannel('com.nexxserve.nexxpass/cli_agent'),
  ];
  setUp(() {
    for (final c in channels) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(c, (_) async => null);
    }
  });
  tearDown(() {
    for (final c in channels) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(c, null);
    }
    SettingsStore.sshAgentEnabled = false;
  });

  Future<void> pumpSsh(
    WidgetTester tester,
    FakeDeveloperSetup setup, {
    bool withKey = true,
  }) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SshAgentSettingsScreen(
            service: SshAgentService(core: _Core(withKey: withKey)),
            setup: setup,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  AppSwitch switchOf(WidgetTester tester, String key) =>
      tester.widget<AppSwitch>(find.byKey(Key(key)));

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
    await tester.pumpAndSettle();
  }

  group('ssh config', () {
    testWidgets('one switch adds and removes the lines', (tester) async {
      SettingsStore.sshAgentEnabled = true;
      final setup = FakeDeveloperSetup();
      await pumpSsh(tester, setup);
      expect(switchOf(tester, 'ssh_config_switch').value, isFalse);
      // The by-hand lines stay folded away while the switch can do it.
      expect(find.text('Use it from Terminal'), findsNothing);

      await tap(tester, 'ssh_config_switch');
      expect(setup.states[SetupItem.ssh], SetupState.on);
      expect(switchOf(tester, 'ssh_config_switch').value, isTrue);

      await tap(tester, 'ssh_config_switch');
      expect(setup.states[SetupItem.ssh], SetupState.off);
    });

    testWidgets('with the agent off it cannot be turned on', (tester) async {
      await pumpSsh(tester, FakeDeveloperSetup());
      expect(switchOf(tester, 'ssh_config_switch').onChanged, isNull);
    });

    testWidgets('with the agent off it can still be turned off', (
      tester,
    ) async {
      final setup = FakeDeveloperSetup({SetupItem.ssh: SetupState.on});
      await pumpSsh(tester, setup);
      await tap(tester, 'ssh_config_switch');
      expect(setup.states[SetupItem.ssh], SetupState.off);
    });

    testWidgets('a linked config is left alone and the lines are shown', (
      tester,
    ) async {
      SettingsStore.sshAgentEnabled = true;
      await pumpSsh(
        tester,
        FakeDeveloperSetup({SetupItem.ssh: SetupState.linked}),
      );
      expect(switchOf(tester, 'ssh_config_switch').onChanged, isNull);
      expect(find.text('Use it from Terminal'), findsOneWidget);
    });

    testWidgets('a hand-made setup shows as on but is not touched', (
      tester,
    ) async {
      SettingsStore.sshAgentEnabled = true;
      await pumpSsh(
        tester,
        FakeDeveloperSetup({SetupItem.ssh: SetupState.manual}),
      );
      expect(switchOf(tester, 'ssh_config_switch').value, isTrue);
      expect(switchOf(tester, 'ssh_config_switch').onChanged, isNull);
    });
  });

  group('git signing', () {
    testWidgets('one switch signs with the offered key', (tester) async {
      SettingsStore.sshAgentEnabled = true;
      final setup = FakeDeveloperSetup();
      await pumpSsh(tester, setup);
      // The git config commands are folded away while the switch can do it.
      expect(find.textContaining('git config --global'), findsNothing);

      await tap(tester, 'git_signing_switch');
      expect(setup.states[SetupItem.git], SetupState.on);
      expect(setup.gitKey, _pub);
      expect(find.textContaining('“Work laptop”'), findsOneWidget);

      await tap(tester, 'git_signing_switch');
      expect(setup.states[SetupItem.git], SetupState.off);
    });

    testWidgets('it waits for the agent', (tester) async {
      await pumpSsh(tester, FakeDeveloperSetup());
      expect(switchOf(tester, 'git_signing_switch').onChanged, isNull);
    });

    testWidgets('without a key it can still be turned off', (tester) async {
      SettingsStore.sshAgentEnabled = true;
      final setup = FakeDeveloperSetup({SetupItem.git: SetupState.on});
      await pumpSsh(tester, setup, withKey: false);
      expect(find.textContaining('no longer offered'), findsOneWidget);
      await tap(tester, 'git_signing_switch');
      expect(setup.states[SetupItem.git], SetupState.off);
    });

    testWidgets('it says when Terminal is not set up', (tester) async {
      SettingsStore.sshAgentEnabled = true;
      final setup = FakeDeveloperSetup();
      await pumpSsh(tester, setup);
      await tap(tester, 'git_signing_switch');
      expect(find.textContaining('“Use in Terminal”'), findsOneWidget);
    });
  });

  group('terminal', () {
    Future<void> pumpCli(WidgetTester tester, FakeDeveloperSetup setup) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CliAgentSettingsScreen(
              nxpPath: '/nonexistent/nxp',
              installer: const FakeNxpInstaller(NxpLinkState.absent),
              setup: setup,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('one switch sets up the shell', (tester) async {
      final setup = FakeDeveloperSetup();
      await pumpCli(tester, setup);
      expect(find.text('Use in Terminal (zsh)'), findsOneWidget);
      await tap(tester, 'shell_setup_switch');
      expect(setup.states[SetupItem.shell], SetupState.on);
      await tester.pumpAndSettle(const Duration(seconds: 5));
      await tap(tester, 'shell_setup_switch');
      expect(setup.states[SetupItem.shell], SetupState.off);
      await tester.pumpAndSettle(const Duration(seconds: 5));
    });

    testWidgets('another shell gets the lines by hand', (tester) async {
      await pumpCli(
        tester,
        FakeDeveloperSetup({SetupItem.shell: SetupState.unsupported}),
      );
      expect(switchOf(tester, 'shell_setup_switch').onChanged, isNull);
      expect(find.textContaining('add the lines by hand'), findsOneWidget);
    });
  });
}
