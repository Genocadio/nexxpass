import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/tokens.dart';
import '../../core/constants/settings_store.dart';
import '../../core/rust_api.dart' as rust;
import '../../widgets/app_switch.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/macos_ui_ref_kit.dart';
import 'ssh_agent_service.dart';

/// macOS settings pane for the SSH agent: turn it on, see the socket, pick
/// how long approvals last, choose which keys are offered and copy the
/// Terminal and Git setup lines.
class SshAgentSettingsScreen extends StatefulWidget {
  const SshAgentSettingsScreen({super.key, this.service});

  /// Defaults to [SshAgentService.instance]; tests pass their own.
  final SshAgentService? service;

  @override
  State<SshAgentSettingsScreen> createState() => _SshAgentSettingsScreenState();
}

class _SshAgentSettingsScreenState extends State<SshAgentSettingsScreen> {
  SshAgentService get _service => widget.service ?? SshAgentService.instance;

  bool _enabled = SettingsStore.sshAgentEnabled;
  int _approvalSeconds = SettingsStore.sshApprovalSeconds;
  Set<String> _hidden = SettingsStore.sshAgentHiddenKeys.toSet();
  SshAgentStatus _status = const SshAgentStatus();
  List<rust.SshAgentKey> _keys = const [];
  bool _keysLoaded = false;
  bool _keysFailed = false;

  static const _approvalChoices = <(int, String)>[
    (0, 'Every time'),
    (300, 'For 5 minutes'),
    (SettingsStore.sshApprovalUntilLock, 'Until the vault locks'),
  ];

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final status = await _service.status();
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
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final accent = MacosUiTokens.accent(isDark);
    final offered = _keys
        .where((k) => k.usable && !_hidden.contains(k.recordUuid))
        .toList();
    final signingKey = offered.firstOrNull;

    return Material(
      color: Colors.transparent,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(36, 16, 36, 28),
        children: [
          Text(
            'SSH Agent',
            style: theme.textTheme.headlineSmall?.copyWith(
              fontSize: 24,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.3,
            ),
          ),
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
                title: 'Status',
                subtitle: _statusText,
                isLast: true,
              ),
            ],
          ),
          if (_enabled) ...[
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
          if (signingKey != null) ...[
            const MacosSectionLabel('Sign Git commits'),
            MacosSettingsCard(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
              children: [
                _Hint(
                  'Signs every commit and tag with “${signingKey.title}”. '
                  'Add the same public key to GitHub or GitLab as a '
                  'signing key.',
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
      ),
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
