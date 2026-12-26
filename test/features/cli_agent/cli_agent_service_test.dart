import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/core/rust/errors.dart' as frb;
import 'package:nexxpass/core/rust_api.dart' as rust;
import 'package:nexxpass/features/cli_agent/cli_agent_service.dart';

import '../../helpers/env_rust_api_fake.dart';

rust.EnvVar _v(String key, String value, {bool secret = true}) => rust.EnvVar(
  key: key,
  value: value,
  secret: secret,
  note: '',
  disabled: false,
);

class _FakeCore implements CliAgentCore {
  bool isUnlocked = true;
  final List<rust.Record> records = [];
  int _next = 0;

  void addStage(
    String project,
    String stage,
    List<rust.EnvVar> vars, {
    bool protected = false,
  }) {
    records.add(
      rust.Record(
        uuid: 'r${_next++}',
        title: '$project · $stage',
        username: '',
        password: '',
        uris: const [],
        createdAt: 0,
        updatedAt: 0,
        recordType: rust.RecordType.environment,
        environment: rust.EnvironmentData(
          project: project,
          stage: stage,
          protected: protected,
          entries: vars,
        ),
      ),
    );
  }

  @override
  bool get unlocked => isUnlocked;

  @override
  Future<List<rust.EnvStage>> listStages() async => [
    for (final r in records)
      rust.EnvStage(
        uuid: r.uuid,
        project: r.environment!.project,
        stage: r.environment!.stage,
        protected: r.environment!.protected,
        variableCount: r.environment!.entries.length,
        updatedAt: 0,
      ),
  ];

  @override
  Future<rust.ResolvedEnv> resolve(String project, String stage) async {
    final r = records
        .where(
          (r) =>
              r.environment!.project == project &&
              r.environment!.stage == stage,
        )
        .firstOrNull;
    if (r == null) throw const frb.NexxError.recordNotFound();
    final e = r.environment!;
    return rust.ResolvedEnv(
      uuid: r.uuid,
      project: e.project,
      stage: e.stage,
      protected: e.protected,
      vars: [
        for (final v in e.entries)
          rust.EnvPair(key: v.key, value: v.value, secret: v.secret),
      ],
      missing: const [],
    );
  }

  @override
  Future<rust.Record> getRecord(String uuid) async =>
      records.firstWhere((r) => r.uuid == uuid);

  @override
  Future<void> updateRecord(rust.Record record) async {
    final i = records.indexWhere((r) => r.uuid == record.uuid);
    records[i] = record;
  }

  @override
  Future<void> addRecord(rust.NewRecord record) async {
    final e = record.environment!;
    addStage(e.project, e.stage, e.entries, protected: e.protected);
  }

  @override
  Future<String?> defaultFolder() async => 'folder';
}

Uint8List _req(Map<String, Object?> body) =>
    Uint8List.fromList(utf8.encode(jsonEncode({'v': 1, ...body})));

Map<String, Object?> _reply(Uint8List bytes) =>
    jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;

const _peer = CliPeer(
  pid: 42,
  process: 'nxp',
  path: '/usr/local/bin/nxp',
  parent: 'zsh',
  cwd: '/Users/dev/code/billing',
);

void main() {
  late _FakeCore core;
  late List<String> prompts;
  late bool approve;
  late DateTime now;
  late CliAgentService service;

  setUpAll(initializeEnvRustApiFake);

  setUp(() {
    SettingsStore.cliAgentEnabled = true;
    SettingsStore.cliApprovalSeconds = 900;
    core = _FakeCore()
      ..addStage('billing', 'development', [
        _v('PORT', '3000', secret: false),
        _v('API_KEY', 'dev-key'),
      ])
      ..addStage('billing', 'production', [
        _v('PORT', '80', secret: false),
        _v('API_KEY', 'prod-key'),
        _v('SENTRY_DSN', 'x'),
      ], protected: true);
    prompts = [];
    approve = true;
    now = DateTime(2026, 12, 25, 12);
    service = CliAgentService(
      core: core,
      approve: (reason) async {
        prompts.add(reason);
        return approve;
      },
      now: () => now,
    );
  });

  Future<Map<String, Object?>> send(
    Map<String, Object?> body, {
    CliPeer peer = _peer,
  }) async => _reply(await service.handle(_req(body), peer: peer));

  test('refuses everything while turned off', () async {
    SettingsStore.cliAgentEnabled = false;
    final r = await send({'op': 'status'});
    expect(r['ok'], false);
    expect(r['error'], 'disabled');
  });

  test('a locked vault answers status but nothing else', () async {
    core.isUnlocked = false;
    expect((await send({'op': 'status'}))['unlocked'], false);
    final r = await send({'op': 'list'});
    expect(r['error'], 'locked');
  });

  test('refuses a newer protocol and malformed input', () async {
    expect((await send({'op': 'list', 'v': 2}))['error'], 'version');
    final bad = await service.handle(
      Uint8List.fromList(utf8.encode('nope')),
      peer: _peer,
    );
    expect(_reply(bad)['error'], 'malformed');
  });

  test('list shows names and counts only, without a prompt', () async {
    final r = await send({'op': 'list'});
    expect(r['ok'], true);
    final stages = (r['stages'] as List).cast<Map<String, Object?>>();
    expect(stages.map((s) => s['stage']), ['development', 'production']);
    expect(stages[1]['protected'], true);
    expect(jsonEncode(r), isNot(contains('dev-key')));
    expect(prompts, isEmpty);
  });

  test(
    'get asks once, then remembers for the same folder and program',
    () async {
      final first = await send({
        'op': 'get',
        'project': 'billing',
        'stage': 'development',
        'command': 'npm start',
      });
      expect(first['ok'], true);
      expect(prompts, hasLength(1));
      expect(prompts.single, contains('nxp (from zsh)'));
      expect(prompts.single, contains('npm start'));
      expect(prompts.single, contains('billing · development'));
      final vars = (first['vars'] as List).cast<Map<String, Object?>>();
      expect(vars.firstWhere((v) => v['key'] == 'API_KEY')['value'], 'dev-key');

      await send({'op': 'get', 'project': 'billing', 'stage': 'development'});
      expect(prompts, hasLength(1), reason: 'remembered');

      await send(
        {'op': 'get', 'project': 'billing', 'stage': 'development'},
        peer: const CliPeer(
          process: 'nxp',
          path: '/usr/local/bin/nxp',
          cwd: '/Users/dev/other',
        ),
      );
      expect(prompts, hasLength(2), reason: 'another folder asks again');

      now = now.add(const Duration(minutes: 16));
      await send({'op': 'get', 'project': 'billing', 'stage': 'development'});
      expect(prompts, hasLength(3), reason: 'the approval lapsed');

      service.forgetApprovals();
      await send({'op': 'get', 'project': 'billing', 'stage': 'development'});
      expect(prompts, hasLength(4), reason: 'lock forgets approvals');
    },
  );

  test('a protected stage asks every time', () async {
    for (var i = 0; i < 2; i++) {
      final r = await send({
        'op': 'get',
        'project': 'billing',
        'stage': 'production',
      });
      expect(r['ok'], true);
    }
    expect(prompts, hasLength(2));
    expect(prompts.first, contains('(protected)'));
  });

  test('a refused prompt returns no values', () async {
    approve = false;
    final r = await send({
      'op': 'get',
      'project': 'billing',
      'stage': 'development',
    });
    expect(r['error'], 'denied');
    expect(jsonEncode(r), isNot(contains('dev-key')));
  });

  test('an unknown stage is reported without a prompt', () async {
    final r = await send({'op': 'get', 'project': 'billing', 'stage': 'qa'});
    expect(r['error'], 'not_found');
    expect(prompts, isEmpty);
  });

  test('diff compares names without values or a prompt', () async {
    final r = await send({
      'op': 'diff',
      'project': 'billing',
      'a': 'development',
      'b': 'production',
    });
    expect(r['only_in_b'], ['SENTRY_DSN']);
    expect(r['different'], containsAll(['PORT', 'API_KEY']));
    expect(jsonEncode(r), isNot(contains('prod-key')));
    expect(prompts, isEmpty);
  });

  test('import creates a stage, then merges into it', () async {
    var r = await send({
      'op': 'import',
      'project': 'shop',
      'stage': 'staging',
      'dotenv': 'DB_PASSWORD=one\nPORT=8080\n',
    });
    expect(r['created'], true);
    expect(r['added'], 2);
    expect(prompts.single, contains('create shop · staging'));

    r = await send({
      'op': 'import',
      'project': 'shop',
      'stage': 'staging',
      'dotenv': 'DB_PASSWORD=two\nNEW_FLAG=1\nPORT=8080\n',
    });
    expect(r['created'], false);
    expect(r['added'], 1);
    expect(r['changed'], 1);
    final env = core.records.last.environment!;
    expect(env.entries.map((e) => '${e.key}=${e.value}'), [
      'DB_PASSWORD=two',
      'PORT=8080',
      'NEW_FLAG=1',
    ]);
    expect(prompts, hasLength(2), reason: 'every write asks');
  });

  test('a prompt never carries control characters from the client', () async {
    await send({
      'op': 'get',
      'project': 'billing',
      'stage': 'development',
      'command': 'npm\nstart\u202Eevil',
    });
    expect(prompts.single, isNot(contains('\n')));
    expect(prompts.single, isNot(contains('\u202E')));
  });
}
