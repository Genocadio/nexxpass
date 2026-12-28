import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/tokens.dart';
import '../../core/constants/settings_store.dart';
import '../../widgets/app_switch.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/info_tip.dart';
import '../../widgets/macos_ui_ref_kit.dart';
import 'cli_agent_service.dart';
import 'nxp_installer.dart';
import '../developer_setup/developer_setup.dart';
import '../settings/widgets/developer_settings_screen.dart';

/// macOS settings pane for the `nxp` command: turn its socket on, install
/// the command, set up Terminal in one switch, pick how long approvals last
/// (`docs/cli-env.md`).
class CliAgentSettingsScreen extends StatefulWidget {
  const CliAgentSettingsScreen({
    super.key,
    this.service,
    this.nxpPath,
    this.installer,
    this.setup,
    this.embedded = false,
  });

  /// Defaults to [CliAgentService.instance]; tests pass their own.
  final CliAgentService? service;

  /// Where the bundled `nxp` is; defaults to beside the app's executable.
  final String? nxpPath;

  /// Defaults to the native installer; tests pass their own.
  final NxpInstaller? installer;

  /// Defaults to the native file setups; tests pass their own.
  final DeveloperSetup? setup;

  /// Drawn inside the Developer pane: no scroll view of its own, and the
  /// title as a group heading.
  final bool embedded;

  @override
  State<CliAgentSettingsScreen> createState() => _CliAgentSettingsScreenState();
}

class _CliAgentSettingsScreenState extends State<CliAgentSettingsScreen> {
  CliAgentService get _service => widget.service ?? CliAgentService.instance;

  bool _enabled = SettingsStore.cliAgentEnabled;
  int _approvalSeconds = SettingsStore.cliApprovalSeconds;
  CliAgentStatus _status = const CliAgentStatus();
  NxpInstallStatus _install = const NxpInstallStatus();
  bool _installing = false;
  SetupStatus _shell = const SetupStatus();
  bool _shellBusy = false;

  DeveloperSetup get _setup => widget.setup ?? const DeveloperSetup();

  NxpInstaller get _installer => widget.installer ?? const NxpInstaller();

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
    DeveloperSetup.changes.addListener(_refreshShell);
    _refresh();
  }

  @override
  void dispose() {
    DeveloperSetup.changes.removeListener(_refreshShell);
    super.dispose();
  }

  void _refreshShell() {
    _setup.status(SetupItem.shell).then((shell) {
      if (mounted) setState(() => _shell = shell);
    });
  }

  Future<void> _setShell(bool on) async {
    setState(() => _shellBusy = true);
    final next = on
        ? await _setup.enable(SetupItem.shell)
        : await _setup.disable(SetupItem.shell);
    if (!mounted) return;
    setState(() {
      _shell = next;
      _shellBusy = false;
    });
    if (next.state == (on ? SetupState.on : SetupState.off)) {
      if (on) AppToast.success(context, 'Open a new Terminal window to use it');
      return;
    }
    final file = next.file.isEmpty ? 'your shell’s startup file' : next.file;
    AppToast.error(
      context,
      next.error.isNotEmpty
          ? 'Could not change $file: ${next.error}'
          : 'Could not change $file',
    );
  }

  String get _shellSubtitle {
    final file = _shell.file.isEmpty ? '~/.zshrc' : _shell.file;
    switch (_shell.state) {
      case SetupState.on:
        return 'nxp and the SSH agent work in new Terminal windows ($file)';
      case SetupState.off:
        return 'Puts nxp on your PATH and lets ssh-add and Git signing find '
            'the SSH agent, in $file';
      default:
        return setupProblem(_shell)!;
    }
  }

  Widget _terminalCard(Color accent) {
    final file = _shell.file.isEmpty
        ? 'your shell’s startup file'
        : _shell.file;
    final lines = _shell.lines.isEmpty ? '' : '\n\n${_shell.lines}';
    return MacosSettingsCard(
      children: [
        MacosSettingsRow(
          title: _shell.shell.isEmpty
              ? 'Use in Terminal'
              : 'Use in Terminal (${_shell.shell})',
          subtitle: _shellSubtitle,
          isLast: true,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              InfoTip(
                'Adds these lines to the end of $file:$lines\n\n'
                'The first puts ~/.local/bin, where nxp is, on your PATH. '
                'The second sets SSH_AUTH_SOCK only while NexxPass’s SSH '
                'agent is running: then ssh-add and Git signing use its '
                'keys instead of another agent’s. They apply in new '
                'Terminal windows. Turning this off, or uninstalling '
                'NexxPass, removes them again.',
              ),
              const SizedBox(width: 8),
              Semantics(
                label: 'Use in Terminal',
                child: AppSwitch(
                  key: const Key('shell_setup_switch'),
                  value: _shell.isOn,
                  activeTrackColor: accent,
                  onChanged: _shellBusy || !_shell.switchable
                      ? null
                      : _setShell,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  void _refresh() {
    _refreshShell();
    _service.status().then((status) {
      if (mounted) setState(() => _status = status);
    });
    _installer.status().then((install) {
      if (mounted) setState(() => _install = install);
    });
  }

  Future<void> _installNxp() async {
    setState(() => _installing = true);
    final result = await _installer.install();
    if (!mounted) return;
    setState(() {
      _install = result;
      _installing = false;
    });
    if (result.state == NxpLinkState.installed) {
      AppToast.success(context, 'nxp installed');
    } else {
      AppToast.error(context, 'nxp could not be installed');
    }
  }

  Future<void> _uninstallNxp() async {
    setState(() => _installing = true);
    final result = await _installer.uninstall();
    if (!mounted) return;
    setState(() {
      _install = result;
      _installing = false;
    });
    if (result.state == NxpLinkState.absent ||
        result.state == NxpLinkState.noFolder) {
      AppToast.success(context, 'nxp uninstalled');
    } else {
      AppToast.error(
        context,
        result.error.isNotEmpty
            ? 'nxp could not be uninstalled: ${result.error}'
            : 'nxp could not be uninstalled',
      );
    }
  }

  /// Removes the link only; shown beside an installed or stale nxp.
  Widget get _uninstallButton => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      const InfoTip(
        'Removes the ~/.local/bin/nxp link, so the nxp command stops '
        'working in Terminal. NexxPass, your Environments and .nxp.yml '
        'files stay as they are; Install puts it back.',
      ),
      const SizedBox(width: 8),
      MacosGlassPillButton(
        key: const Key('nxp_uninstall'),
        label: 'Uninstall',
        onPressed: _installing ? null : _uninstallNxp,
      ),
    ],
  );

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

  /// The command a person runs themselves when the app may not: it never
  /// replaces a file it did not make, and the sandbox cannot create
  /// `~/.local/bin`.
  String get _linkCommand =>
      'mkdir -p ~/.local/bin && ln -s "$_nxpPath" ~/.local/bin/nxp';

  static const _pathLine = 'export PATH="\$HOME/.local/bin:\$PATH"';

  List<Widget> _installSection() {
    final accent = MacosUiTokens.accentOf(context);
    final state = _install.state;
    final Widget lead;
    if (_install.translocated) {
      lead = const _Hint(
        'Move NexxPass to the Applications folder and open it from there '
        'first: macOS runs it from a temporary copy until then.',
      );
    } else if (state == NxpLinkState.installed) {
      lead = Row(
        key: const Key('nxp_installed'),
        children: [
          Icon(Icons.check_circle_rounded, size: 18, color: accent),
          const SizedBox(width: 8),
          const Expanded(child: Text('nxp is installed in ~/.local/bin')),
          const SizedBox(width: 12),
          _uninstallButton,
        ],
      );
    } else if (state == NxpLinkState.absent || state == NxpLinkState.stale) {
      final repair = state == NxpLinkState.stale;
      lead = Row(
        children: [
          Expanded(
            child: _Hint(
              repair
                  ? 'nxp in ~/.local/bin points to another copy of NexxPass.'
                  : 'Put nxp in your PATH as ~/.local/bin/nxp, a link into '
                        'NexxPass that follows its updates.',
            ),
          ),
          const SizedBox(width: 12),
          MacosGlassPillButton(
            key: const Key('nxp_install'),
            label: repair ? 'Repair' : 'Install nxp',
            primary: true,
            onPressed: _installing ? null : _installNxp,
          ),
          if (repair) ...[const SizedBox(width: 8), _uninstallButton],
        ],
      );
    } else if (state == NxpLinkState.foreign) {
      lead = const _Hint(
        '~/.local/bin/nxp is already another file, so NexxPass leaves it '
        'alone. Remove or rename it, then come back here.',
      );
    } else {
      // No ~/.local/bin (the sandbox may only write the one file), or the
      // installer did not answer: the command does the same by hand.
      lead = const _Hint('Link the nxp inside NexxPass into your PATH, once:');
    }
    final byHand =
        !_install.translocated &&
        (state == NxpLinkState.noFolder || state == NxpLinkState.unknown);
    return [
      lead,
      if (byHand) _CommandBlock(text: _linkCommand, onCopy: _copy),
      // The Terminal switch does this when it can.
      if (!_shell.switchable && _shell.state != SetupState.manual) ...[
        const SizedBox(height: 10),
        const _Hint(
          'If ~/.local/bin is not in your PATH yet, add this line to ~/.zshrc:',
        ),
        _CommandBlock(text: _pathLine, onCopy: _copy),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final accent = MacosUiTokens.accentOf(context);

    return SettingsPaneBody(
      embedded: widget.embedded,
      title: 'Command Line',
      children: [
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
        const MacosSectionLabel('Terminal'),
        _terminalCard(accent),
        if (_enabled) ...[
          const MacosSectionLabel('Install'),
          MacosSettingsCard(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
            children: _bundled
                ? _installSection()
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
