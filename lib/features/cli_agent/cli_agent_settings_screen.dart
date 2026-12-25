import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/tokens.dart';
import '../../core/constants/settings_store.dart';
import '../../widgets/app_switch.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/macos_ui_ref_kit.dart';
import 'cli_agent_service.dart';

/// macOS settings pane for the `nxp` command: turn its socket on, install
/// the command, pick how long approvals last (`docs/cli-env.md`).
class CliAgentSettingsScreen extends StatefulWidget {
  const CliAgentSettingsScreen({super.key, this.service, this.nxpPath});

  /// Defaults to [CliAgentService.instance]; tests pass their own.
  final CliAgentService? service;

  /// Where the bundled `nxp` is; defaults to beside the app's executable.
  final String? nxpPath;

  @override
  State<CliAgentSettingsScreen> createState() => _CliAgentSettingsScreenState();
}

class _CliAgentSettingsScreenState extends State<CliAgentSettingsScreen> {
  CliAgentService get _service => widget.service ?? CliAgentService.instance;

  bool _enabled = SettingsStore.cliAgentEnabled;
  int _approvalSeconds = SettingsStore.cliApprovalSeconds;
  CliAgentStatus _status = const CliAgentStatus();

  static const _approvalChoices = <(int, String)>[
    (0, 'Every time'),
    (900, 'For 15 minutes'),
    (SettingsStore.sshApprovalUntilLock, 'Until the vault locks'),
  ];

  String get _nxpPath =>
      widget.nxpPath ?? '${File(Platform.resolvedExecutable).parent.path}/nxp';

  bool get _bundled => File(_nxpPath).existsSync();

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final status = await _service.status();
    if (mounted) setState(() => _status = status);
  }

  Future<void> _setEnabled(bool v) async {
    setState(() => _enabled = v);
    final status = await _service.setEnabled(v);
    if (!mounted) return;
    setState(() => _status = status);
    if (v && !status.running) {
      AppToast.error(context, 'The command line socket could not start');
    }
  }

  void _setApproval(int seconds) {
    SettingsStore.cliApprovalSeconds = seconds;
    _service.forgetApprovals();
    setState(() => _approvalSeconds = seconds);
  }

  Future<void> _copy(String text, String what) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) AppToast.success(context, '$what copied');
  }

  String get _statusText {
    if (!_enabled) return 'Off';
    if (!_status.running) return 'Not running';
    if (_status.linkProblem.isNotEmpty) return _status.linkProblem;
    return 'Listening on ~/.nxp-cli.sock';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final accent = MacosUiTokens.accent(isDark);

    return Material(
      color: Colors.transparent,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(36, 16, 36, 28),
        children: [
          Text(
            'Command Line',
            style: theme.textTheme.headlineSmall?.copyWith(
              fontSize: 24,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.3,
            ),
          ),
          const MacosSectionLabel('nxp command'),
          MacosSettingsCard(
            children: [
              MacosSettingsRow(
                title: 'Let nxp use Environments',
                subtitle:
                    'Terminal commands can ask for a project’s environment '
                    'variables; values leave the vault only after Touch ID '
                    'or your password',
                trailing: Semantics(
                  label: 'Let nxp use Environments',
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
            const MacosSectionLabel('Install'),
            MacosSettingsCard(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
              children: _bundled
                  ? [
                      const _Hint(
                        'Link the nxp that ships inside NexxPass into your '
                        'PATH, once:',
                      ),
                      _CommandBlock(
                        text:
                            'mkdir -p ~/.local/bin && ln -sf '
                            '"$_nxpPath" ~/.local/bin/nxp',
                        onCopy: _copy,
                      ),
                      const SizedBox(height: 8),
                      const _Hint(
                        'If ~/.local/bin is not in your PATH yet, add '
                        'export PATH="\$HOME/.local/bin:\$PATH" to ~/.zshrc.',
                      ),
                    ]
                  : const [
                      _Hint(
                        'This build of NexxPass does not include nxp. Build '
                        'it from the source with: cargo install --path cli',
                      ),
                    ],
            ),
            const MacosSectionLabel('Use it in a project'),
            MacosSettingsCard(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
              children: [
                const _Hint(
                  'Name the project once; .nxp.yml holds names only, so it '
                  'is safe to commit. Add variables here under '
                  'Environments, or import an existing .env:',
                ),
                _CommandBlock(
                  text:
                      'nxp init -p my-app -s development\n'
                      'nxp import .env\n'
                      'nxp run -- npm start\n'
                      'nxp run -s staging -- ./deploy.sh\n'
                      'nxp diff development production',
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
                'After you approve a stage for a program in a folder, how '
                'long it can read that stage without asking. Protected '
                'stages and imports always ask.',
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
        ],
      ),
    );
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
