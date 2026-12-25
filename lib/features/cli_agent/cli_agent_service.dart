import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../core/constants/settings_store.dart';
import '../../core/rust/errors.dart' as frb;
import '../../core/rust_api.dart' as rust;
import '../../services/sync/sync_engine.dart';
import '../../services/vault_service.dart';
import '../vault/providers/vault_provider.dart' show defaultFolderUuid;
import 'cli_agent_protocol.dart';

/// The process on the other end of a CLI connection, as the kernel reports
/// it: program, parent and working directory.
@immutable
class CliPeer {
  final int pid;
  final String process;
  final String path;
  final String parent;
  final String cwd;

  const CliPeer({
    this.pid = 0,
    this.process = '',
    this.path = '',
    this.parent = '',
    this.cwd = '',
  });

  /// `nxp (from zsh)`, or `an unknown program`.
  String get label {
    if (process.isEmpty) return 'an unknown program';
    if (parent.isEmpty || parent == process) return process;
    return '$process (from $parent)';
  }
}

/// The vault calls the CLI agent makes, behind an interface for tests.
abstract class CliAgentCore {
  bool get unlocked;
  Future<List<rust.EnvStage>> listStages();
  Future<rust.ResolvedEnv> resolve(String project, String stage);
  Future<rust.Record> getRecord(String uuid);
  Future<void> updateRecord(rust.Record record);
  Future<void> addRecord(rust.NewRecord record);
  Future<String?> defaultFolder();
}

class VaultCliAgentCore implements CliAgentCore {
  const VaultCliAgentCore();

  @override
  bool get unlocked => VaultService.instance.isUnlocked();

  @override
  Future<List<rust.EnvStage>> listStages() => rust.envListStages();

  @override
  Future<rust.ResolvedEnv> resolve(String project, String stage) =>
      rust.envResolveStage(project: project, stage: stage);

  @override
  Future<rust.Record> getRecord(String uuid) =>
      VaultService.instance.getRecord(uuid);

  @override
  Future<void> updateRecord(rust.Record record) async {
    await VaultService.instance.updateRecord(record);
    _announce();
  }

  @override
  Future<void> addRecord(rust.NewRecord record) async {
    await VaultService.instance.addRecord(record);
    _announce();
  }

  /// The write came from outside the UI: tell open screens to reload, the
  /// same signal a sync pull sends.
  void _announce() => SyncEngine.instance.syncRevisionNotifier.value++;

  @override
  Future<String?> defaultFolder() async =>
      defaultFolderUuid(await VaultService.instance.listFolders());
}

/// Native socket state, from `MacOSSocketAgent.status()`.
@immutable
class CliAgentStatus {
  final bool running;
  final String linkPath;
  final bool linked;
  final String linkProblem;

  const CliAgentStatus({
    this.running = false,
    this.linkPath = '',
    this.linked = false,
    this.linkProblem = '',
  });

  factory CliAgentStatus.fromMap(Map<Object?, Object?>? m) => CliAgentStatus(
    running: m?['running'] == true,
    linkPath: (m?['linkPath'] as String?) ?? '',
    linked: m?['linked'] == true,
    linkProblem: (m?['linkProblem'] as String?) ?? '',
  );
}

/// The `nxp` command's policy (`docs/cli-env.md`): which requests are
/// answered, when the user is asked, and what is remembered.
///
/// - Off unless turned on in Settings; a locked vault answers `locked`.
/// - `list` and `diff` show names only and need no prompt.
/// - `get` (values) and `import` (a write) ask with Touch ID. An approved
///   `get` is remembered per project, stage, folder and program for the
///   chosen time; a protected stage and any `import` ask every time.
/// - Any error answers an error object; nothing throws back to native.
class CliAgentService {
  CliAgentService({
    CliAgentCore core = const VaultCliAgentCore(),
    Future<bool> Function(String reason)? approve,
    DateTime Function()? now,
  }) : _core = core, // ignore: prefer_initializing_formals
       _approveOverride = approve,
       _now = now ?? DateTime.now;

  static final CliAgentService instance = CliAgentService();

  static const MethodChannel _channel = MethodChannel(
    'com.nexxserve.nexxpass/cli_agent',
  );

  final CliAgentCore _core;
  final Future<bool> Function(String reason)? _approveOverride;
  final DateTime Function() _now;

  /// Approved scope → when it lapses; `null` lasts until [forgetApprovals].
  final Map<String, DateTime?> _approvals = {};

  /// Prompts one at a time.
  Future<void> _promptChain = Future.value();

  bool get _isMacOS => !kIsWeb && Platform.isMacOS;

  /// Connects the channel and starts or clears the socket to match the
  /// setting. macOS only.
  Future<void> initialize() async {
    if (!_isMacOS) return;
    _channel.setMethodCallHandler(_onNativeCall);
    await _invokeStatus(SettingsStore.cliAgentEnabled ? 'start' : 'stop');
  }

  Future<CliAgentStatus> status() => _invokeStatus('status');

  Future<CliAgentStatus> setEnabled(bool enabled) async {
    SettingsStore.cliAgentEnabled = enabled;
    if (!enabled) forgetApprovals();
    return _invokeStatus(enabled ? 'start' : 'stop');
  }

  /// On vault lock, and when the agent or the approval time changes.
  void forgetApprovals() => _approvals.clear();

  Future<CliAgentStatus> _invokeStatus(String method) async {
    if (!_isMacOS) return const CliAgentStatus();
    try {
      final m = await _channel.invokeMethod<Map<Object?, Object?>>(method);
      return CliAgentStatus.fromMap(m);
    } catch (e) {
      debugPrint('[CliAgent] $method failed: $e');
      return const CliAgentStatus();
    }
  }

  Future<Object?> _onNativeCall(MethodCall call) async {
    final args = (call.arguments as Map<Object?, Object?>?) ?? const {};
    switch (call.method) {
      case 'request':
        final message = args['message'];
        if (message is! Uint8List) {
          return CliProtocol.error('malformed', 'Not a request.');
        }
        return handle(
          message,
          peer: CliPeer(
            pid: (args['pid'] as int?) ?? 0,
            process: (args['process'] as String?) ?? '',
            path: (args['path'] as String?) ?? '',
            parent: (args['parent'] as String?) ?? '',
            cwd: (args['cwd'] as String?) ?? '',
          ),
        );
      case 'closed':
        return null;
    }
    throw MissingPluginException(call.method);
  }

  /// Answers one request. Never throws.
  Future<Uint8List> handle(Uint8List message, {required CliPeer peer}) async {
    if (!SettingsStore.cliAgentEnabled) {
      return CliProtocol.error(
        'disabled',
        'The nxp command is turned off in NexxPass Settings.',
      );
    }
    final req = CliProtocol.decode(message);
    if (req == null) return CliProtocol.error('malformed', 'Not JSON.');
    final v = req['v'];
    if (v is! int || v > CliProtocol.version) {
      return CliProtocol.error(
        'version',
        'This nxp speaks a newer protocol than this NexxPass. Update NexxPass.',
      );
    }
    final op = req['op'];
    if (op == 'status') {
      return CliProtocol.ok({'unlocked': _core.unlocked});
    }
    if (!_core.unlocked) {
      return CliProtocol.error('locked', 'Unlock NexxPass, then try again.');
    }
    try {
      return switch (op) {
        'list' => await _list(),
        'get' => await _get(req, peer),
        'diff' => await _diff(req),
        'import' => await _import(req, peer),
        _ => CliProtocol.error('unsupported', 'Unknown request "$op".'),
      };
    } on frb.NexxError catch (e) {
      return CliProtocol.error('failed', _nexxMessage(e));
    } catch (e) {
      debugPrint('[CliAgent] $op failed: $e');
      return CliProtocol.error('failed', 'NexxPass could not answer.');
    }
  }

  Future<Uint8List> _list() async {
    final stages = await _core.listStages();
    return CliProtocol.ok({
      'stages': [
        for (final s in stages)
          {
            'project': s.project,
            'stage': s.stage,
            'protected': s.protected,
            'variables': s.variableCount,
          },
      ],
    });
  }

  Future<Uint8List> _get(Map<String, Object?> req, CliPeer peer) async {
    final project = _string(req['project']);
    final stage = _string(req['stage']);
    if (project.isEmpty || stage.isEmpty) {
      return CliProtocol.error(
        'malformed',
        'A project and a stage are needed.',
      );
    }
    final rust.ResolvedEnv env;
    try {
      env = await _core.resolve(project, stage);
    } on frb.NexxError catch (e) {
      if (e is frb.NexxError_RecordNotFound) return _notFound(project, stage);
      rethrow;
    }
    final command = CliProtocol.shown(_string(req['command']));
    final purpose = _string(req['purpose']) == 'export' ? 'export' : 'run';
    final scope = [project, stage, peer.cwd, peer.path, purpose].join('\u0000');
    final remember = !env.protected && peer.path.isNotEmpty;
    if (!(remember && _approved(scope))) {
      final what = purpose == 'export'
          ? 'print'
          : command.isEmpty
          ? 'use'
          : 'run “$command” with';
      final ok = await _prompt(
        'let ${peer.label}${_inFolder(peer)} $what the '
        '${env.vars.length} variable${env.vars.length == 1 ? '' : 's'} of '
        '$project · $stage${env.protected ? ' (protected)' : ''}',
      );
      if (!ok) return CliProtocol.error('denied', 'Not approved.');
      if (remember) _remember(scope);
    }
    return CliProtocol.ok({
      'project': env.project,
      'stage': env.stage,
      'protected': env.protected,
      'vars': [
        for (final p in env.vars)
          {'key': p.key, 'value': p.value, 'secret': p.secret},
      ],
      'missing': env.missing,
    });
  }

  Future<Uint8List> _diff(Map<String, Object?> req) async {
    final project = _string(req['project']);
    final a = _string(req['a']);
    final b = _string(req['b']);
    final stages = await _core.listStages();
    String? uuidOf(String stage) => stages
        .where((s) => s.project == project && s.stage == stage)
        .map((s) => s.uuid)
        .firstOrNull;
    final ua = uuidOf(a), ub = uuidOf(b);
    if (ua == null) return _notFound(project, a);
    if (ub == null) return _notFound(project, b);
    final ea = (await _core.getRecord(ua)).environment?.entries ?? const [];
    final eb = (await _core.getRecord(ub)).environment?.entries ?? const [];
    final d = rust.envDiff(a: ea, b: eb);
    return CliProtocol.ok({
      'only_in_a': d.onlyInA,
      'only_in_b': d.onlyInB,
      'different': d.different,
      'same': d.same,
    });
  }

  Future<Uint8List> _import(Map<String, Object?> req, CliPeer peer) async {
    final project = _string(req['project']);
    final stage = _string(req['stage']);
    final text = _string(req['dotenv']);
    if (!rust.envIsValidName(name: project) ||
        !rust.envIsValidName(name: stage)) {
      return CliProtocol.error(
        'malformed',
        'Project and stage names use letters, digits, - _ and .',
      );
    }
    final parsed = rust.envParseDotenv(text: text);
    if (parsed.entries.isEmpty) {
      return CliProtocol.error('empty', 'No variables found in that file.');
    }
    final stages = await _core.listStages();
    final existing = stages
        .where((s) => s.project == project && s.stage == stage)
        .firstOrNull;
    final protectedStage =
        existing?.protected ?? rust.envLooksLikeProduction(stage: stage);
    final ok = await _prompt(
      'let ${peer.label}${_inFolder(peer)} '
      '${existing == null ? 'create' : 'change'} $project · $stage with '
      '${parsed.entries.length} variable${parsed.entries.length == 1 ? '' : 's'}',
    );
    if (!ok) return CliProtocol.error('denied', 'Not approved.');

    var added = 0, changed = 0;
    if (existing == null) {
      final folder = await _core.defaultFolder();
      await _core.addRecord(
        rust.NewRecord(
          title: '$project · $stage',
          username: '',
          password: '',
          tags: const [],
          recordType: rust.RecordType.environment,
          uris: const [],
          folderUuid: folder,
          environment: rust.EnvironmentData(
            project: project,
            stage: stage,
            protected: protectedStage,
            entries: parsed.entries,
          ),
        ),
      );
      added = parsed.entries.length;
    } else {
      final record = await _core.getRecord(existing.uuid);
      final env = record.environment!;
      final entries = [...env.entries];
      for (final e in parsed.entries) {
        final i = entries.indexWhere((x) => x.key == e.key);
        if (i < 0) {
          entries.add(e);
          added++;
        } else if (entries[i].value != e.value ||
            entries[i].disabled != e.disabled) {
          entries[i] = rust.EnvVar(
            key: e.key,
            value: e.value,
            secret: entries[i].secret,
            note: e.note.isEmpty ? entries[i].note : e.note,
            disabled: e.disabled,
          );
          changed++;
        }
      }
      await _core.updateRecord(
        withEnvironment(
          record,
          rust.EnvironmentData(
            project: env.project,
            stage: env.stage,
            protected: env.protected,
            entries: entries,
          ),
        ),
      );
    }
    return CliProtocol.ok({
      'created': existing == null,
      'added': added,
      'changed': changed,
      'warnings': parsed.warnings,
    });
  }

  Uint8List _notFound(String project, String stage) => CliProtocol.error(
    'not_found',
    'No stage "$stage" in project "$project". Run `nxp list` to see them.',
  );

  static String _inFolder(CliPeer peer) {
    if (peer.cwd.isEmpty) return '';
    final home = Platform.environment['HOME'] ?? '';
    final shown = home.isNotEmpty && peer.cwd.startsWith(home)
        ? '~${peer.cwd.substring(home.length)}'
        : peer.cwd;
    return ' in ${CliProtocol.shown(shown, max: 60)}';
  }

  static String _string(Object? v) => v is String ? v : '';

  static String _nexxMessage(frb.NexxError e) => switch (e) {
    frb.NexxError_InvalidRecord(:final field0) => field0,
    _ => 'NexxPass could not answer.',
  };

  bool _approved(String scope) {
    if (!_approvals.containsKey(scope)) return false;
    final until = _approvals[scope];
    if (until == null || _now().isBefore(until)) return true;
    _approvals.remove(scope);
    return false;
  }

  void _remember(String scope) {
    final seconds = SettingsStore.cliApprovalSeconds;
    if (seconds == 0) return;
    _approvals[scope] = seconds == SettingsStore.sshApprovalUntilLock
        ? null
        : _now().add(Duration(seconds: seconds));
  }

  Future<bool> _prompt(String reason) {
    final completer = Completer<bool>();
    _promptChain = _promptChain.then((_) async {
      try {
        completer.complete(await _askUser(reason));
      } catch (_) {
        completer.complete(false);
      }
    });
    return completer.future;
  }

  Future<bool> _askUser(String reason) async {
    final override = _approveOverride;
    if (override != null) return override(reason);
    if (!_isMacOS) return false;
    final ok = await _channel.invokeMethod<bool>('confirm', {'reason': reason});
    return ok ?? false;
  }
}

/// [record] with its environment replaced; every other field rides through.
@visibleForTesting
rust.Record withEnvironment(rust.Record record, rust.EnvironmentData env) =>
    rust.Record(
      uuid: record.uuid,
      title: record.title,
      username: record.username,
      password: record.password,
      url: record.url,
      totpSecret: record.totpSecret,
      uris: record.uris,
      notes: record.notes,
      tags: record.tags,
      favorite: record.favorite,
      archived: record.archived,
      createdAt: record.createdAt,
      updatedAt: record.updatedAt,
      recordType: record.recordType,
      login: record.login,
      secureNote: record.secureNote,
      card: record.card,
      identity: record.identity,
      sshKey: record.sshKey,
      wifi: record.wifi,
      database: record.database,
      apiCredential: record.apiCredential,
      environment: env,
      passkey: record.passkey,
      customFields: record.customFields,
      securityQuestions: record.securityQuestions,
      passwordHistory: record.passwordHistory,
      linkedRecords: record.linkedRecords,
      folderUuid: record.folderUuid,
      attachments: record.attachments,
      trashedAt: record.trashedAt,
    );
