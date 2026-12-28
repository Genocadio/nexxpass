import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/tokens.dart';
import '../../core/constants/settings_store.dart';
import '../../core/rust_api.dart' as rust;
import '../../widgets/app_switch.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/info_tip.dart';
import '../../widgets/macos_ui_ref_kit.dart';
import 'ssh_agent_service.dart';
import '../developer_setup/developer_setup.dart';
import '../settings/widgets/developer_settings_screen.dart';

/// macOS settings pane for the SSH agent: turn it on, see the socket, pick
/// how long approvals last, choose which keys are offered, and send ssh and
/// Git signing to it in one switch each (or copy the lines by hand).
class SshAgentSettingsScreen extends StatefulWidget {
  const SshAgentSettingsScreen({
    super.key,
    this.service,
    this.setup,
    this.embedded = false,
  });

  /// Defaults to [SshAgentService.instance]; tests pass their own.
  final SshAgentService? service;

  /// Defaults to the native file setups; tests pass their own.
  final DeveloperSetup? setup;

  /// Drawn inside the Developer pane: no scroll view of its own, and the
  /// title as a group heading.
  final bool embedded;

  @override
  State<SshAgentSettingsScreen> createState() => _SshAgentSettingsScreenState();
}

class _SshAgentSettingsScreenState extends State<SshAgentSettingsScreen> {
  SshAgentService get _service => widget.service ?? SshAgentService.instance;
  DeveloperSetup get _setup => widget.setup ?? const DeveloperSetup();

  bool _enabled = SettingsStore.sshAgentEnabled;
  int _approvalSeconds = SettingsStore.sshApprovalSeconds;
  Set<String> _hidden = SettingsStore.sshAgentHiddenKeys.toSet();
  SshAgentStatus _status = const SshAgentStatus();
  List<rust.SshAgentKey> _keys = const [];
  bool _keysLoaded = false;
  bool _keysFailed = false;
  SetupStatus _config = const SetupStatus();
  SetupStatus _git = const SetupStatus();
  SetupStatus _shell = const SetupStatus();
  bool _configBusy = false;
  bool _gitBusy = false;

  /// "Set up by hand" is open.
  bool _showManual = false;

  static const _approvalChoices = <(int, String)>[
    (0, 'Every time'),
    (300, 'For 5 minutes'),
    (SettingsStore.sshApprovalUntilLock, 'Until the vault locks'),
  ];

  @override
  void initState() {
    super.initState();
    DeveloperSetup.changes.addListener(_refreshSetups);
    _refresh();
  }

  @override
  void dispose() {
    DeveloperSetup.changes.removeListener(_refreshSetups);
    super.dispose();
  }

  /// Another pane (Command Line's Terminal switch) changed a file.
  Future<void> _refreshSetups() async {
    final config = await _setup.status(SetupItem.ssh);
    final git = await _setup.status(SetupItem.git);
    final shell = await _setup.status(SetupItem.shell);
    if (!mounted) return;
    setState(() {
      _config = config;
      _git = git;
      _shell = shell;
    });
  }

  Future<void> _refresh() async {
    final status = await _service.status();
    final config = await _setup.status(SetupItem.ssh);
    final git = await _setup.status(SetupItem.git);
    final shell = await _setup.status(SetupItem.shell);
    List<rust.SshAgentKey> keys = const [];
    var failed = false;
    try {
      keys = await _service.listKeys();
    } catch (_) {
      failed = true;
    }
    if (!mounted) return;
    setState(() {
      _status = status;
      _config = config;
      _git = git;
      _shell = shell;
      _keys = keys;
      _keysLoaded = true;
      _keysFailed = failed;
    });
  }

  Future<void> _setEnabled(bool v) async {
    setState(() => _enabled = v);
    final status = await _service.setEnabled(v);
    if (!mounted) return;
    setState(() => _status = status);
    if (v && !status.running) {
      AppToast.error(context, 'The SSH agent could not start');
    }
  }

  Future<void> _setConfig(bool on) async {
    setState(() => _configBusy = true);
    final next = on
        ? await _setup.enable(SetupItem.ssh)
        : await _setup.disable(SetupItem.ssh);
    if (!mounted) return;
    setState(() {
      _config = next;
      _configBusy = false;
    });
    _reportIfFailed(next, on, '~/.ssh/config');
  }

  Future<void> _setGit(bool on, rust.SshAgentKey? key) async {
    setState(() => _gitBusy = true);
    final next = on && key != null
        ? await _setup.enable(SetupItem.git, publicKey: key.publicKey)
        : await _setup.disable(SetupItem.git);
    if (!mounted) return;
    setState(() {
      _git = next;
      _gitBusy = false;
    });
    _reportIfFailed(next, on, '~/.gitconfig');
  }

  void _reportIfFailed(SetupStatus next, bool on, String file) {
    if (next.state == (on ? SetupState.on : SetupState.off)) return;
    AppToast.error(
      context,
      next.error.isNotEmpty
          ? 'Could not change $file: ${next.error}'
          : 'Could not change $file',
    );
  }

  String get _configSubtitle {
    switch (_config.state) {
      case SetupState.on:
        return _config.otherAgent
            ? 'On. Another IdentityAgent in ~/.ssh/config still wins for '
                  'the hosts it names'
            : 'ssh, git and scp use NexxPass for every host';
      case SetupState.off:
        return _enabled
            ? 'Adds two lines to ~/.ssh/config; turning it off removes them'
            : 'Turn on the agent above first';
      default:
        return setupProblem(_config)!;
    }
  }

  String _gitSubtitle(rust.SshAgentKey? key) {
    final problem = setupProblem(_git);
    if (problem != null) return problem;
    final own = _git.ownSigning
        ? ' Your own signing lines in ~/.gitconfig are overridden meanwhile.'
        : '';
    if (_git.state == SetupState.on) {
      if (key == null || _git.key != key.publicKey) {
        return 'Signs with a key that is no longer offered: turn this off'
            '${key == null ? '' : ' and on again to use “${key.title}”'}.$own';
      }
      final needsShell = _shell.state != SetupState.on
          ? ' Git finds the agent through “Use in Terminal” (Command Line).'
          : '';
      return 'Signs every commit and tag with “${key.title}”. Add its public '
          'key to GitHub or GitLab as a signing key.$needsShell$own';
    }
    if (!_enabled) return 'Turn on the agent above first';
    if (key == null) return 'Offer an SSH key to sign with first';
    return 'Signs every commit and tag with “${key.title}”, with Touch ID '
        'each time.$own';
  }

  void _setApproval(int seconds) {
    SettingsStore.sshApprovalSeconds = seconds;
    _service.forgetApprovals();
    setState(() => _approvalSeconds = seconds);
  }

  void _setOffered(rust.SshAgentKey key, bool offered) {
    final next = {..._hidden};
    offered ? next.remove(key.recordUuid) : next.add(key.recordUuid);
    SettingsStore.sshAgentHiddenKeys = next.toList();
    setState(() => _hidden = next);
  }

  Future<void> _copy(String text, String what) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) AppToast.success(context, '$what copied');
  }

  /// What the ssh switch adds, when the native side has not said.
  static const _sshLines = 'Host *\n  IdentityAgent "~/.nxp-ssh.sock"';

  /// `~/.nxp-ssh.sock`, or the full socket path when the link is missing.
  String get _agentPath => _status.linked || _status.socketPath.isEmpty
      ? '~/.nxp-ssh.sock'
      : _status.socketPath;

  String get _statusText {
    if (!_enabled) return 'Off';
    if (!_status.running) return 'Not running';
    if (_status.linkProblem.isNotEmpty) return _status.linkProblem;
    return 'Listening on $_agentPath';
  }

  @override
  Widget build(BuildContext context) {
    final accent = MacosUiTokens.accentOf(context);
    final offered = _keys
        .where((k) => k.usable && !_hidden.contains(k.recordUuid))
        .toList();
    final signingKey = offered.firstOrNull;

    return SettingsPaneBody(
      embedded: widget.embedded,
      title: 'SSH Agent',
      children: [
        const MacosSectionLabel('Agent'),
        MacosSettingsCard(
          children: [
            MacosSettingsRow(
              title: 'Use SSH keys from NexxPass',
              subtitle:
                  'ssh, git and other Terminal tools can ask to use your '
                  'SSH keys; each use needs Touch ID or your password',
              trailing: Semantics(
                label: 'Use SSH keys from NexxPass',
                child: AppSwitch(
                  value: _enabled,
                  activeTrackColor: accent,
                  onChanged: _setEnabled,
                ),
              ),
            ),
            MacosSettingsRow(
              title: 'Use with ssh and git',
              subtitle: _configSubtitle,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  InfoTip(
                    'Adds these lines to the end of ~/.ssh/config:\n\n'
                    '${_config.lines.isEmpty ? _sshLines : _config.lines}\n\n'
                    'Your own lines stay as they are and still win for the '
                    'hosts they name. The first change keeps a copy of the '
                    'file as ~/.ssh/config.nexxpass-backup. Turning this off, '
                    'or uninstalling NexxPass, removes the lines again.',
                  ),
                  const SizedBox(width: 8),
                  Semantics(
                    label: 'Use with ssh and git',
                    child: AppSwitch(
                      key: const Key('ssh_config_switch'),
                      value: _config.isOn,
                      activeTrackColor: accent,
                      // Turning it off is always allowed; on needs the agent.
                      onChanged:
                          _configBusy ||
                              !_config.switchable ||
                              (!_enabled && _config.state != SetupState.on)
                          ? null
                          : _setConfig,
                    ),
                  ),
                ],
              ),
            ),
            MacosSettingsRow(
              title: 'Status',
              subtitle: _statusText,
              isLast: true,
            ),
          ],
        ),
        if (_enabled) ...[
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const Key('ssh_manual_toggle'),
              onPressed: () => setState(() => _showManual = !_showManual),
              icon: Icon(
                _showManual
                    ? Icons.expand_less_rounded
                    : Icons.expand_more_rounded,
                size: 18,
              ),
              label: const Text('Set up by hand'),
            ),
          ),
        ],
        if (_enabled && (_showManual || !_config.switchable)) ...[
          const MacosSectionLabel('Use it from Terminal'),
          MacosSettingsCard(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
            children: [
              const _Hint('For this shell (add it to ~/.zshrc to keep it):'),
              _CommandBlock(
                text: 'export SSH_AUTH_SOCK=$_agentPath',
                onCopy: _copy,
              ),
              const SizedBox(height: 12),
              const _Hint('Or for ssh and git only, in ~/.ssh/config:'),
              _CommandBlock(
                text: 'Host *\n  IdentityAgent "$_agentPath"',
                onCopy: _copy,
              ),
            ],
          ),
        ],
        const MacosSectionLabel('Ask again'),
        MacosSettingsCard(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
          children: [
            const _Hint(
              'After you approve a key for a program, how long it can use '
              'that key without asking. Forwarded connections always ask.',
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (seconds, label) in _approvalChoices)
                  MacosChoiceChip(
                    label: label,
                    selected: _approvalSeconds == seconds,
                    onTap: () => _setApproval(seconds),
                  ),
              ],
            ),
          ],
        ),
        const MacosSectionLabel('Keys'),
        MacosSettingsCard(children: _keyRows(accent)),
        if (signingKey != null || _git.state == SetupState.on) ...[
          const MacosSectionLabel('Sign Git commits'),
          MacosSettingsCard(
            children: [
              MacosSettingsRow(
                title: 'Sign Git commits',
                subtitle: _gitSubtitle(signingKey),
                isLast: true,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const InfoTip(
                      'Sets Git to sign every commit and tag with this SSH '
                      'key (gpg.format ssh, user.signingkey, commit.gpgsign '
                      'and tag.gpgsign) in a file NexxPass owns, and adds '
                      'three lines to ~/.gitconfig that include it.\n\n'
                      'Git signs through ssh-keygen, which finds the agent '
                      'through SSH_AUTH_SOCK: “Use in Terminal” sets it.\n\n'
                      'Turning this off, or uninstalling NexxPass, removes '
                      'both again.',
                    ),
                    const SizedBox(width: 8),
                    Semantics(
                      label: 'Sign Git commits',
                      child: AppSwitch(
                        key: const Key('git_signing_switch'),
                        value: _git.isOn,
                        activeTrackColor: accent,
                        onChanged:
                            _gitBusy ||
                                !_git.switchable ||
                                ((signingKey == null || !_enabled) &&
                                    _git.state != SetupState.on)
                            ? null
                            : (v) => _setGit(v, signingKey),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
        if (signingKey != null && (_showManual || !_git.switchable)) ...[
          const MacosSectionLabel('Sign Git commits by hand'),
          MacosSettingsCard(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
            children: [
              const _Hint(
                'Add this public key to GitHub or GitLab as a '
                'signing key, then run:',
              ),
              _CommandBlock(
                text:
                    'git config --global gpg.format ssh\n'
                    'git config --global user.signingkey '
                    '"key::${signingKey.publicKey}"\n'
                    'git config --global commit.gpgsign true\n'
                    'git config --global tag.gpgsign true',
                onCopy: _copy,
              ),
            ],
          ),
        ],
      ],
    );
  }

  List<Widget> _keyRows(Color accent) {
    if (!_keysLoaded) {
      return const [MacosSettingsRow(title: 'Loading…', isLast: true)];
    }
    if (_keysFailed) {
      return const [
        MacosSettingsRow(
          title: 'Unlock the vault to see your SSH keys',
          isLast: true,
        ),
      ];
    }
    if (_keys.isEmpty) {
      return const [
        MacosSettingsRow(
          title: 'No SSH keys yet',
          subtitle:
              'Add an SSH Key item with an OpenSSH private key '
              '(Ed25519 or ECDSA)',
          isLast: true,
        ),
      ];
    }
    return [
      for (final (i, key) in _keys.indexed)
        MacosSettingsRow(
          title: key.title,
          subtitle: key.usable
              ? '${key.algorithm} · ${key.fingerprint}'
              : key.problem,
          isLast: i == _keys.length - 1,
          trailing: key.usable
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'Copy public key',
                      icon: const Icon(Icons.copy_rounded, size: 18),
                      onPressed: () => _copy(key.publicKey, 'Public key'),
                    ),
                    Semantics(
                      label: 'Offer ${key.title} to SSH',
                      child: AppSwitch(
                        value: !_hidden.contains(key.recordUuid),
                        activeTrackColor: accent,
                        onChanged: (v) => _setOffered(key, v),
                      ),
                    ),
                  ],
                )
              : null,
        ),
    ];
  }
}

class _Hint extends StatelessWidget {
  const _Hint(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12.5,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// A monospaced, selectable command with a copy button.
class _CommandBlock extends StatelessWidget {
  const _CommandBlock({required this.text, required this.onCopy});
  final String text;
  final Future<void> Function(String text, String what) onCopy;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
      decoration: BoxDecoration(
        color: MacosUiTokens.pillFill(isDark),
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(color: MacosUiTokens.hairline(isDark)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 6),
              child: SelectableText(
                text,
                style: TextStyle(
                  fontFamily: 'Menlo',
                  fontSize: 12,
                  height: 1.45,
                  color: scheme.onSurface,
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: 'Copy',
            icon: const Icon(Icons.copy_rounded, size: 16),
            onPressed: () => onCopy(text, 'Command'),
          ),
        ],
      ),
    );
  }
}
