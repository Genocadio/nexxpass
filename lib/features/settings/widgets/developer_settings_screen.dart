import 'package:material_ui/material_ui.dart';

import '../../cli_agent/cli_agent_settings_screen.dart';
import '../../ssh_agent/ssh_agent_settings_screen.dart';

/// macOS settings: the tools for developers in one pane, the SSH agent and
/// the `nxp` command line, instead of a sidebar entry each.
class DeveloperSettingsScreen extends StatelessWidget {
  const DeveloperSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return const SettingsPaneBody(
      title: 'Developer',
      children: [
        SshAgentSettingsScreen(embedded: true),
        SizedBox(height: 12),
        CliAgentSettingsScreen(embedded: true),
      ],
    );
  }
}

/// The body of a macOS settings pane: a title and its sections in a scroll
/// view, or, [embedded] in another pane, the sections under a smaller
/// heading with no scroll view of their own.
class SettingsPaneBody extends StatelessWidget {
  const SettingsPaneBody({
    super.key,
    required this.title,
    required this.children,
    this.embedded = false,
  });

  final String title;
  final List<Widget> children;
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (embedded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 14),
            child: Text(
              title,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          ...children,
        ],
      );
    }
    return Material(
      color: Colors.transparent,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(36, 16, 36, 28),
        children: [
          Text(
            title,
            style: theme.textTheme.headlineSmall?.copyWith(
              fontSize: 24,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.3,
            ),
          ),
          ...children,
        ],
      ),
    );
  }
}
