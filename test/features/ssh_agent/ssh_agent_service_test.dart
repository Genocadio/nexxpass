import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/core/rust_api.dart' as rust;
import 'package:nexxpass/features/ssh_agent/ssh_agent_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

Uint8List _b(List<int> v) => Uint8List.fromList(v);

rust.SshAgentRequest _req(
  rust.SshAgentRequestKind kind, {
  List<int> keyBlob = const [],
  rust.SshSignPurposeKind purpose = rust.SshSignPurposeKind.unknown,
  String loginUser = '',
  String namespace = '',
  List<int> sessionId = const [],
  String hostFingerprint = '',
  bool forwarding = false,
  rust.SshBindStatus bind = rust.SshBindStatus.none,
}) => rust.SshAgentRequest(
  kind: kind,
  keyBlob: _b(keyBlob),
  data: _b(const [9, 9, 9]),
  flags: 0,
  purpose: purpose,
  loginUser: loginUser,
  sshsigNamespace: namespace,
  sessionId: _b(sessionId),
  hostKeyFingerprint: hostFingerprint,
  isForwarding: forwarding,
  bindStatus: bind,
);

rust.SshAgentKey _key(String uuid, List<int> blob, {bool usable = true}) =>
    rust.SshAgentKey(
      recordUuid: uuid,
      title: 'Key $uuid',
      algorithm: 'ssh-ed25519',
      fingerprint: 'SHA256:$uuid',
      publicKey: 'ssh-ed25519 AAAA $uuid',
      keyBlob: _b(blob),
      usable: usable,
      problem: usable ? '' : 'broken',
    );

/// Each message is `[index]` into [requests]; Rust is not loaded.
class _FakeCore implements SshAgentCore {
  final List<rust.SshAgentRequest> requests = [];
  List<rust.SshAgentKey> keys = [];
  bool locked = false;
  final List<String> signed = [];
  List<String> lastOffered = [];

  Uint8List msg(rust.SshAgentRequest r) {
    requests.add(r);
    return _b([requests.length - 1]);
  }

  @override
  Future<rust.SshAgentRequest> parse(Uint8List message) async =>
      requests[message[0]];

  @override
  Future<List<rust.SshAgentKey>> listKeys() async {
    if (locked) throw StateError('locked');
    return keys;
  }

  @override
  Future<Uint8List> identitiesAnswer(List<rust.SshAgentKey> keys) async {
    lastOffered = keys.map((k) => k.recordUuid).toList();
    return _b([12, keys.length]);
  }

  @override
  Future<Uint8List> sign(String uuid, Uint8List blob, Uint8List data) async {
    signed.add(uuid);
    return _b([14]);
  }
}

void main() {
  late _FakeCore core;
  late List<SshApprovalRequest> prompts;
  late bool approve;
  late DateTime now;
  late SshAgentService service;
  const ssh = SshAgentPeer(
    pid: 42,
    process: 'ssh',
    path: '/usr/bin/ssh',
    parent: 'git',
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SettingsStore.init();
    SettingsStore.sshAgentEnabled = true;
    SettingsStore.sshApprovalSeconds = 300;
    SettingsStore.sshAgentHiddenKeys = const [];
    core = _FakeCore()
      ..keys = [
        _key('a', [1, 1]),
        _key('b', [2, 2]),
        _key('rsa', [3, 3], usable: false),
      ];
    prompts = [];
    approve = true;
    now = DateTime(2026, 12, 25, 10);
    service = SshAgentService(
      core: core,
      approve: (r) async {
        prompts.add(r);
        return approve;
      },
      now: () => now,
    );
  });

  Future<Uint8List> send(
    rust.SshAgentRequest r, {
    int connection = 1,
    SshAgentPeer peer = ssh,
  }) => service.handle(core.msg(r), connection: connection, peer: peer);

  rust.SshAgentRequest login(List<int> blob, {List<int> session = const [7]}) =>
      _req(
        rust.SshAgentRequestKind.sign,
        keyBlob: blob,
        purpose: rust.SshSignPurposeKind.login,
        loginUser: 'git',
        sessionId: session,
      );

  test('offers usable, not hidden keys', () async {
    SettingsStore.sshAgentHiddenKeys = ['b'];
    final reply = await send(_req(rust.SshAgentRequestKind.identities));
    expect(reply, [12, 1]);
    expect(core.lastOffered, ['a']);
  });

  test('a locked vault offers no keys and signs nothing', () async {
    core.locked = true;
    expect(await send(_req(rust.SshAgentRequestKind.identities)), [12, 0]);
    expect(await send(login([1, 1])), SshAgentService.failure);
    expect(prompts, isEmpty);
  });

  test('everything fails while the agent is off', () async {
    SettingsStore.sshAgentEnabled = false;
    expect(
      await send(_req(rust.SshAgentRequestKind.identities)),
      SshAgentService.failure,
    );
    expect(await send(login([1, 1])), SshAgentService.failure);
  });

  test('signs after approval and says who asks for what', () async {
    expect(await send(login([1, 1])), [14]);
    expect(core.signed, ['a']);
    expect(prompts.single.reason, contains('ssh (from git)'));
    expect(prompts.single.reason, contains('sign in as “git”'));
    expect(prompts.single.reason, contains('Key a'));
  });

  test('a refused prompt signs nothing', () async {
    approve = false;
    expect(await send(login([1, 1])), SshAgentService.failure);
    expect(core.signed, isEmpty);
  });

  test(
    'unknown, hidden and unusable keys are refused without asking',
    () async {
      SettingsStore.sshAgentHiddenKeys = ['b'];
      for (final blob in [
        [9, 9],
        [2, 2],
        [3, 3],
      ]) {
        expect(await send(login(blob)), SshAgentService.failure);
      }
      expect(prompts, isEmpty);
      expect(core.signed, isEmpty);
    },
  );

  test('approval is remembered per key, program and purpose', () async {
    await send(login([1, 1]));
    await send(login([1, 1]));
    expect(prompts, hasLength(1));

    // Another key, another program, or Git signing asks again.
    await send(login([2, 2]));
    await send(
      login([1, 1]),
      peer: const SshAgentPeer(process: 'scp', path: '/usr/bin/scp'),
    );
    await send(
      _req(
        rust.SshAgentRequestKind.sign,
        keyBlob: [1, 1],
        purpose: rust.SshSignPurposeKind.sshSig,
        namespace: 'git',
      ),
    );
    expect(prompts, hasLength(4));
    expect(prompts.last.reason, contains('sign a Git commit'));

    // The window lapses.
    now = now.add(const Duration(minutes: 6));
    await send(login([1, 1]));
    expect(prompts, hasLength(5));
  });

  test('"every time" never remembers; lock forgets "until lock"', () async {
    SettingsStore.sshApprovalSeconds = 0;
    await send(login([1, 1]));
    await send(login([1, 1]));
    expect(prompts, hasLength(2));

    SettingsStore.sshApprovalSeconds = SettingsStore.sshApprovalUntilLock;
    await send(login([1, 1]));
    now = now.add(const Duration(days: 1));
    await send(login([1, 1]));
    expect(prompts, hasLength(3));
    service.forgetApprovals();
    await send(login([1, 1]));
    expect(prompts, hasLength(4));
  });

  test('an unverified session bind taints the connection', () async {
    final bind = _req(
      rust.SshAgentRequestKind.sessionBind,
      sessionId: [7],
      bind: rust.SshBindStatus.invalid,
    );
    expect(await send(bind), SshAgentService.failure);
    expect(await send(login([1, 1])), SshAgentService.failure);
    expect(prompts, isEmpty);
    // Other connections are unaffected.
    expect(await send(login([1, 1]), connection: 2), [14]);
  });

  test(
    'a bound connection signs only its own session and names the host',
    () async {
      final bind = _req(
        rust.SshAgentRequestKind.sessionBind,
        sessionId: [7],
        hostFingerprint: 'SHA256:abcdefghijklmnopqrstuvwxyz',
        bind: rust.SshBindStatus.verified,
      );
      expect(await send(bind), SshAgentService.success);
      expect(await send(login([1, 1], session: [8])), SshAgentService.failure);
      expect(await send(login([1, 1], session: [7])), [14]);
      expect(prompts.single.reason, contains('on host SHA256:abcdefghijkl'));
    },
  );

  test('forwarded connections always ask', () async {
    final bind = _req(
      rust.SshAgentRequestKind.sessionBind,
      sessionId: [7],
      forwarding: true,
      bind: rust.SshBindStatus.verified,
    );
    await send(bind);
    await send(login([1, 1]));
    await send(login([1, 1]));
    expect(prompts, hasLength(2));
    expect(prompts.first.reason, contains('forwarded'));
  });

  test('forwarded connections sign logins only', () async {
    await send(
      _req(
        rust.SshAgentRequestKind.sessionBind,
        sessionId: [7],
        forwarding: true,
        bind: rust.SshBindStatus.verified,
      ),
    );
    for (final purpose in [
      rust.SshSignPurposeKind.sshSig,
      rust.SshSignPurposeKind.unknown,
    ]) {
      final r = _req(
        rust.SshAgentRequestKind.sign,
        keyBlob: [1, 1],
        purpose: purpose,
        namespace: 'git',
      );
      expect(await send(r), SshAgentService.failure);
    }
    expect(prompts, isEmpty);
    expect(core.signed, isEmpty);
  });

  test('an RSA host key binding is declined without tainting', () async {
    final bind = _req(
      rust.SshAgentRequestKind.sessionBind,
      sessionId: [7],
      bind: rust.SshBindStatus.unsupportedHostKey,
    );
    expect(await send(bind), SshAgentService.failure);
    // The Ed25519 login on that same connection still works.
    expect(await send(login([1, 1], session: [7])), [14]);
    // But only for the session the client bound.
    expect(await send(login([1, 1], session: [8])), SshAgentService.failure);
    // No host was verified, so the prompt names none.
    expect(prompts.single.reason, isNot(contains('on host')));
  });

  test('an unsupported binding still marks a forwarded connection', () async {
    await send(
      _req(
        rust.SshAgentRequestKind.sessionBind,
        sessionId: [7],
        forwarding: true,
        bind: rust.SshBindStatus.unsupportedHostKey,
      ),
    );
    final sig = _req(
      rust.SshAgentRequestKind.sign,
      keyBlob: [1, 1],
      purpose: rust.SshSignPurposeKind.sshSig,
      namespace: 'git',
    );
    expect(await send(sig), SshAgentService.failure);
    await send(login([1, 1]));
    expect(prompts.single.reason, contains('forwarded'));
  });

  test('logins match any session bound on a multiplexed socket', () async {
    for (final id in [7, 8]) {
      await send(
        _req(
          rust.SshAgentRequestKind.sessionBind,
          sessionId: [id],
          hostFingerprint: 'SHA256:host$id',
          bind: rust.SshBindStatus.verified,
        ),
      );
    }
    SettingsStore.sshApprovalSeconds = 0;
    expect(await send(login([1, 1], session: [7])), [14]);
    expect(prompts.last.reason, contains('SHA256:host7'));
    expect(await send(login([1, 1], session: [8])), [14]);
    expect(prompts.last.reason, contains('SHA256:host8'));
    expect(await send(login([1, 1], session: [9])), SshAgentService.failure);
  });

  test('closing a connection drops its bindings', () async {
    await send(
      _req(
        rust.SshAgentRequestKind.sessionBind,
        sessionId: [7],
        bind: rust.SshBindStatus.invalid,
      ),
    );
    expect(await send(login([1, 1])), SshAgentService.failure);
    // Simulates the native `closed` call for connection 1.
    service.debugCloseConnection(1);
    expect(await send(login([1, 1])), [14]);
  });

  test('unsupported and malformed messages fail', () async {
    for (final kind in [
      rust.SshAgentRequestKind.unsupported,
      rust.SshAgentRequestKind.malformed,
    ]) {
      expect(await send(_req(kind)), SshAgentService.failure);
    }
  });

  test('prompts run one at a time', () async {
    var open = 0;
    var maxOpen = 0;
    service = SshAgentService(
      core: core,
      approve: (r) async {
        open++;
        maxOpen = open > maxOpen ? open : maxOpen;
        await Future<void>.delayed(const Duration(milliseconds: 5));
        open--;
        return true;
      },
      now: () => now,
    );
    SettingsStore.sshApprovalSeconds = 0;
    await Future.wait([
      for (var i = 0; i < 4; i++) send(login([1, 1])),
    ]);
    expect(maxOpen, 1);
    expect(core.signed, hasLength(4));
  });
}
