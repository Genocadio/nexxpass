import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../core/constants/settings_store.dart';
import '../../core/rust_api.dart' as rust;

/// The process on the other end of an agent connection, as the kernel
/// reports it (`LOCAL_PEERPID`): e.g. `ssh`, started by `git`.
@immutable
class SshAgentPeer {
  final int pid;
  final String process;
  final String path;
  final String parent;

  const SshAgentPeer({
    this.pid = 0,
    this.process = '',
    this.path = '',
    this.parent = '',
  });

  /// `ssh (from git)`, `ssh-keygen`, or `an unknown program`.
  String get label {
    if (process.isEmpty) return 'an unknown program';
    if (parent.isEmpty || parent == process) return process;
    return '$process (from $parent)';
  }
}

/// What the approval prompt needs to say.
@immutable
class SshApprovalRequest {
  final String keyTitle;
  final String reason;
  const SshApprovalRequest({required this.keyTitle, required this.reason});
}

/// The Rust calls the agent makes, behind an interface so tests can run
/// without the native library.
abstract class SshAgentCore {
  Future<rust.SshAgentRequest> parse(Uint8List message);
  Future<List<rust.SshAgentKey>> listKeys();
  Future<Uint8List> identitiesAnswer(List<rust.SshAgentKey> keys);
  Future<Uint8List> sign(String recordUuid, Uint8List keyBlob, Uint8List data);
}

class RustSshAgentCore implements SshAgentCore {
  const RustSshAgentCore();

  @override
  Future<rust.SshAgentRequest> parse(Uint8List message) =>
      rust.sshAgentParseRequest(message: message);

  @override
  Future<List<rust.SshAgentKey>> listKeys() => rust.sshAgentListKeys();

  @override
  Future<Uint8List> identitiesAnswer(List<rust.SshAgentKey> keys) =>
      rust.sshAgentIdentitiesAnswer(keys: keys);

  @override
  Future<Uint8List> sign(
    String recordUuid,
    Uint8List keyBlob,
    Uint8List data,
  ) => rust.sshAgentSign(recordUuid: recordUuid, keyBlob: keyBlob, data: data);
}

/// Native socket state, from `MacOSSshAgent.status()`.
@immutable
class SshAgentStatus {
  final bool running;
  final String socketPath;
  final String linkPath;
  final bool linked;
  final String linkProblem;

  const SshAgentStatus({
    this.running = false,
    this.socketPath = '',
    this.linkPath = '',
    this.linked = false,
    this.linkProblem = '',
  });

  factory SshAgentStatus.fromMap(Map<Object?, Object?>? m) => SshAgentStatus(
    running: m?['running'] == true,
    socketPath: (m?['socketPath'] as String?) ?? '',
    linkPath: (m?['linkPath'] as String?) ?? '',
    linked: m?['linked'] == true,
    linkProblem: (m?['linkProblem'] as String?) ?? '',
  );
}

/// What a `session-bind@openssh.com` told us about one connection.
class _Binding {
  final Uint8List sessionId;
  final String hostFingerprint;
  final bool forwarded;
  _Binding(this.sessionId, this.hostFingerprint, this.forwarded);
}

class _Connection {
  final List<_Binding> bindings = [];

  /// A binding whose host signature did not verify: nothing on this
  /// connection is signed (OpenSSH's own agent does the same).
  bool tainted = false;

  bool get forwarded => bindings.any((b) => b.forwarded);
}

/// The macOS SSH agent's policy: which keys are offered, when the user is
/// asked, and which requests are refused. Fails closed: a locked vault, an
/// unknown key, a refused prompt or any error answers `SSH_AGENT_FAILURE`.
class SshAgentService {
  SshAgentService({
    SshAgentCore core = const RustSshAgentCore(),
    Future<bool> Function(SshApprovalRequest request)? approve,
    DateTime Function()? now,
  }) : _core = core, // ignore: prefer_initializing_formals
       _approveOverride = approve,
       _now = now ?? DateTime.now;

  static final SshAgentService instance = SshAgentService();

  static const MethodChannel _channel = MethodChannel(
    'com.nexxserve.nexxpass/ssh_agent',
  );

  /// `SSH_AGENT_FAILURE`.
  static final Uint8List failure = Uint8List.fromList(const [5]);

  /// `SSH_AGENT_SUCCESS`.
  static final Uint8List success = Uint8List.fromList(const [6]);

  final SshAgentCore _core;
  final Future<bool> Function(SshApprovalRequest request)? _approveOverride;
  final DateTime Function() _now;

  final Map<int, _Connection> _connections = {};

  /// Approved (key, program, purpose) → when the approval lapses; `null`
  /// lasts until [forgetApprovals].
  final Map<String, DateTime?> _approvals = {};

  /// Prompts one at a time: two Touch ID sheets at once confuse everyone.
  Future<void> _promptChain = Future.value();

  bool get _isMacOS => !kIsWeb && Platform.isMacOS;

  /// Connects the channel and starts the socket when the setting is on.
  /// With it off, `stop` clears a socket and `~/.nxp-ssh.sock` left behind
  /// by a crash, a force-quit, or turning the agent off elsewhere.
  /// macOS only; a no-op elsewhere.
  Future<void> initialize() async {
    if (!_isMacOS) return;
    _channel.setMethodCallHandler(_onNativeCall);
    await _invokeStatus(SettingsStore.sshAgentEnabled ? 'start' : 'stop');
  }

  Future<SshAgentStatus> status() => _invokeStatus('status');

  /// Every SSH key record, usable or not, for the settings pane. Throws
  /// while the vault is locked.
  Future<List<rust.SshAgentKey>> listKeys() => _core.listKeys();

  /// Turns the agent on or off and returns the socket's state.
  Future<SshAgentStatus> setEnabled(bool enabled) async {
    SettingsStore.sshAgentEnabled = enabled;
    if (!enabled) {
      forgetApprovals();
      _connections.clear();
    }
    return _invokeStatus(enabled ? 'start' : 'stop');
  }

  Future<SshAgentStatus> _invokeStatus(String method) async {
    if (!_isMacOS) return const SshAgentStatus();
    try {
      final m = await _channel.invokeMethod<Map<Object?, Object?>>(method);
      return SshAgentStatus.fromMap(m);
    } catch (e) {
      debugPrint('[SshAgent] $method failed: $e');
      return const SshAgentStatus();
    }
  }

  /// Forgets what one connection bound; native calls it when it closes.
  @visibleForTesting
  void debugCloseConnection(int connection) => _connections.remove(connection);

  /// Drops every remembered approval: on vault lock and when the agent or
  /// the approval window changes.
  void forgetApprovals() => _approvals.clear();

  Future<Object?> _onNativeCall(MethodCall call) async {
    final args = (call.arguments as Map<Object?, Object?>?) ?? const {};
    final connection = (args['connection'] as int?) ?? 0;
    switch (call.method) {
      case 'request':
        final message = args['message'];
        if (message is! Uint8List) return failure;
        return handle(
          message,
          connection: connection,
          peer: SshAgentPeer(
            pid: (args['pid'] as int?) ?? 0,
            process: (args['process'] as String?) ?? '',
            path: (args['path'] as String?) ?? '',
            parent: (args['parent'] as String?) ?? '',
          ),
        );
      case 'closed':
        debugCloseConnection(connection);
        return null;
    }
    throw MissingPluginException(call.method);
  }

  /// Answers one agent message. Never throws.
  Future<Uint8List> handle(
    Uint8List message, {
    required int connection,
    required SshAgentPeer peer,
  }) async {
    if (!SettingsStore.sshAgentEnabled) return failure;
    try {
      final req = await _core.parse(message);
      final conn = _connections.putIfAbsent(connection, _Connection.new);
      switch (req.kind) {
        case rust.SshAgentRequestKind.identities:
          return await _identities();
        case rust.SshAgentRequestKind.sessionBind:
          return _bind(req, conn);
        case rust.SshAgentRequestKind.sign:
          return await _sign(req, conn, peer);
        case rust.SshAgentRequestKind.unsupported:
        case rust.SshAgentRequestKind.malformed:
          return failure;
      }
    } catch (e) {
      debugPrint('[SshAgent] request failed: $e');
      return failure;
    }
  }

  Uint8List _bind(rust.SshAgentRequest req, _Connection conn) {
    switch (req.bindStatus) {
      case rust.SshBindStatus.verified:
        conn.bindings.add(
          _Binding(req.sessionId, req.hostKeyFingerprint, req.isForwarding),
        );
        return success;
      case rust.SshBindStatus.unsupportedHostKey:
        // A host key type the agent cannot check (e.g. RSA): decline, so ssh
        // knows the binding was not accepted, but keep the connection. The
        // session id and forwarding flag come from the local ssh client, not
        // the server, so they still count.
        conn.bindings.add(_Binding(req.sessionId, '', req.isForwarding));
        return failure;
      case rust.SshBindStatus.invalid:
      case rust.SshBindStatus.none:
        conn.tainted = true;
        return failure;
    }
  }

  Future<List<rust.SshAgentKey>> _offeredKeys() async {
    final hidden = SettingsStore.sshAgentHiddenKeys.toSet();
    final keys = await _core.listKeys();
    return keys
        .where((k) => k.usable && !hidden.contains(k.recordUuid))
        .toList();
  }

  Future<Uint8List> _identities() async {
    List<rust.SshAgentKey> keys;
    try {
      keys = await _offeredKeys();
    } catch (_) {
      // Locked vault: an empty list lets ssh move on to its other methods
      // instead of failing the whole login.
      keys = const [];
    }
    return _core.identitiesAnswer(keys);
  }

  Future<Uint8List> _sign(
    rust.SshAgentRequest req,
    _Connection conn,
    SshAgentPeer peer,
  ) async {
    if (conn.tainted) return failure;
    final keys = await _offeredKeys();
    final key = keys
        .where((k) => listEquals(k.keyBlob, req.keyBlob))
        .firstOrNull;
    if (key == null) return failure;

    // Over a forwarded agent only logins are signed: a remote host must not
    // be able to sign Git commits or arbitrary data with the user's keys
    // (OpenSSH's own agent refuses the same).
    if (conn.forwarded && req.purpose != rust.SshSignPurposeKind.login) {
      return failure;
    }

    _Binding? binding;
    if (req.purpose == rust.SshSignPurposeKind.login &&
        conn.bindings.isNotEmpty) {
      // A bound connection may only sign logins for a session it bound. One
      // socket can carry several (ControlMaster, chained forwarding).
      binding = conn.bindings
          .where((b) => listEquals(b.sessionId, req.sessionId))
          .lastOrNull;
      if (binding == null) return failure;
    }

    final purpose = switch (req.purpose) {
      rust.SshSignPurposeKind.login => 'login',
      rust.SshSignPurposeKind.sshSig => 'sig:${req.sshsigNamespace}',
      rust.SshSignPurposeKind.unknown => 'other',
    };
    final cacheKey = '${key.recordUuid}\u0000${peer.path}\u0000$purpose';
    final remember = !conn.forwarded && peer.path.isNotEmpty;

    if (!(remember && _approved(cacheKey))) {
      final ok = await _prompt(
        SshApprovalRequest(
          keyTitle: key.title,
          reason: describeRequest(
            req,
            key.title,
            peer,
            hostFingerprint: binding?.hostFingerprint ?? '',
            forwarded: conn.forwarded,
          ),
        ),
      );
      if (!ok) return failure;
      if (remember) _remember(cacheKey);
    }
    return _core.sign(key.recordUuid, req.keyBlob, req.data);
  }

  bool _approved(String cacheKey) {
    if (!_approvals.containsKey(cacheKey)) return false;
    final until = _approvals[cacheKey];
    if (until == null || _now().isBefore(until)) return true;
    _approvals.remove(cacheKey);
    return false;
  }

  void _remember(String cacheKey) {
    final seconds = SettingsStore.sshApprovalSeconds;
    if (seconds == 0) return;
    _approvals[cacheKey] = seconds == SettingsStore.sshApprovalUntilLock
        ? null
        : _now().add(Duration(seconds: seconds));
  }

  Future<bool> _prompt(SshApprovalRequest request) {
    final completer = Completer<bool>();
    _promptChain = _promptChain.then((_) async {
      try {
        completer.complete(await _askUser(request));
      } catch (_) {
        completer.complete(false);
      }
    });
    return completer.future;
  }

  Future<bool> _askUser(SshApprovalRequest request) async {
    final override = _approveOverride;
    if (override != null) return override(request);
    if (!_isMacOS) return false;
    final ok = await _channel.invokeMethod<bool>('confirm', {
      'reason': request.reason,
    });
    return ok ?? false;
  }

  /// The prompt's sentence. macOS shows it as “NexxPass is trying to …”.
  @visibleForTesting
  static String describeRequest(
    rust.SshAgentRequest req,
    String keyTitle,
    SshAgentPeer peer, {
    String hostFingerprint = '',
    bool forwarded = false,
  }) {
    final who = peer.label;
    final key = 'SSH key “$keyTitle”';
    final String what = switch (req.purpose) {
      rust.SshSignPurposeKind.login =>
        'let $who sign in as “${req.loginUser}” with $key'
            '${hostFingerprint.isEmpty ? '' : ' on host ${_shortFingerprint(hostFingerprint)}'}',
      rust.SshSignPurposeKind.sshSig when req.sshsigNamespace == 'git' =>
        'let $who sign a Git commit or tag with $key',
      rust.SshSignPurposeKind.sshSig =>
        'let $who sign “${req.sshsigNamespace}” data with $key',
      rust.SshSignPurposeKind.unknown => 'let $who sign data with $key',
    };
    return forwarded ? '$what through a forwarded agent connection' : what;
  }

  static String _shortFingerprint(String fp) =>
      fp.length > 19 ? '${fp.substring(0, 19)}…' : fp;
}
