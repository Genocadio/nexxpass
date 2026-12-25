import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/tokens.dart';
import '../../../services/clipboard_service.dart';
import '../../../widgets/app_switch.dart';
import '../env_draft.dart';

/// The editor for an Environment record: project, stage, protection and the
/// variable list, with `.env` paste and copy. Shared by the mobile and macOS
/// record editors.
class EnvironmentFields extends StatelessWidget {
  const EnvironmentFields({super.key, required this.draft, this.onMessage});

  final EnvDraft draft;

  /// Shows a short notice (pasted counts, warnings, copied).
  final void Function(String message)? onMessage;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: draft,
      builder: (context, _) => _build(context),
    );
  }

  Widget _build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = TextStyle(color: scheme.onSurfaceVariant, fontSize: 12.5);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('env-project'),
                controller: draft.projectCtrl,
                decoration: const InputDecoration(
                  labelText: 'Project',
                  hintText: 'billing-api',
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                key: const ValueKey('env-stage'),
                controller: draft.stageCtrl,
                decoration: const InputDecoration(
                  labelText: 'Stage',
                  hintText: 'development',
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 6,
          children: [
            for (final s in const ['development', 'staging', 'production'])
              ActionChip(
                label: Text(s),
                onPressed: () => draft.stageCtrl.text = s,
              ),
          ],
        ),
        AppSwitchListTile(
          key: const ValueKey('env-protected'),
          contentPadding: EdgeInsets.zero,
          value: draft.protected,
          onChanged: draft.setProtected,
          title: const Text('Protected stage'),
          subtitle: Text(
            'The nxp command asks every time and never remembers approval.',
            style: muted,
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Text(
              'Variables',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const Spacer(),
            TextButton.icon(
              key: const ValueKey('env-paste'),
              onPressed: () => _paste(context),
              icon: const Icon(Icons.content_paste_rounded, size: 18),
              label: const Text('Paste .env'),
            ),
            IconButton(
              tooltip: 'Copy as .env',
              onPressed: draft.rows.isEmpty ? null : _copy,
              icon: const Icon(Icons.copy_rounded, size: 18),
            ),
          ],
        ),
        if (draft.rows.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              'No variables yet. Add one, or paste the contents of a .env file.',
              style: muted,
            ),
          ),
        for (final row in draft.rows) _row(context, row),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const ValueKey('env-add'),
            onPressed: () => draft.addRow(),
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('Add variable'),
          ),
        ),
      ],
    );
  }

  Widget _row(BuildContext context, EnvRowDraft row) {
    final scheme = Theme.of(context).colorScheme;
    final mono = TextStyle(
      fontFamily: 'Menlo',
      fontFamilyFallback: const ['monospace', 'Courier'],
      fontSize: 13,
      decoration: row.disabled ? TextDecoration.lineThrough : null,
      color: row.disabled ? scheme.onSurfaceVariant : null,
    );
    final hidden = row.secret && !row.revealed;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 4,
            child: TextField(
              controller: row.keyCtrl,
              style: mono,
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp('[A-Za-z0-9_]')),
              ],
              decoration: const InputDecoration(
                hintText: 'NAME',
                isDense: true,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 6,
            child: TextField(
              controller: row.valueCtrl,
              style: mono,
              obscureText: hidden,
              maxLines: hidden ? 1 : null,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                hintText: 'value',
                isDense: true,
                suffixIcon: row.secret
                    ? IconButton(
                        tooltip: row.revealed ? 'Hide' : 'Show',
                        onPressed: () => draft.toggleRevealed(row),
                        icon: Icon(
                          row.revealed
                              ? Icons.visibility_off_rounded
                              : Icons.visibility_rounded,
                          size: 18,
                        ),
                      )
                    : null,
              ),
            ),
          ),
          PopupMenuButton<String>(
            tooltip: 'Variable options',
            icon: Icon(
              row.secret ? Icons.lock_rounded : Icons.lock_open_rounded,
              size: 18,
              color: scheme.onSurfaceVariant,
            ),
            shape: const RoundedRectangleBorder(
              borderRadius: AppRadius.radiusMd,
            ),
            onSelected: (choice) => switch (choice) {
              'secret' => draft.toggleSecret(row),
              'disabled' => draft.toggleDisabled(row),
              _ => draft.removeRow(row),
            },
            itemBuilder: (_) => [
              CheckedPopupMenuItem(
                value: 'secret',
                checked: row.secret,
                child: const Text('Secret (masked)'),
              ),
              CheckedPopupMenuItem(
                value: 'disabled',
                checked: row.disabled,
                child: const Text('Disabled'),
              ),
              const PopupMenuItem(value: 'remove', child: Text('Remove')),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _paste(BuildContext context) async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text ?? '';
    if (text.trim().isEmpty) {
      onMessage?.call('The clipboard has no text to read as .env.');
      return;
    }
    final before = draft.rows.length;
    final warnings = draft.mergeDotenv(text);
    final added = draft.rows.length - before;
    final note = warnings.isEmpty
        ? ''
        : ' ${warnings.length} line${warnings.length == 1 ? '' : 's'} '
              'skipped or merged.';
    onMessage?.call(
      'Read $added new variable${added == 1 ? '' : 's'} from the clipboard.$note',
    );
  }

  void _copy() {
    // Secret values ride along, so the copy clears itself like a password.
    final after = ClipboardService.instance.copyWithAutoClear(draft.toDotenv());
    onMessage?.call(
      'Copied as .env, secrets included. Clears in ${after.inSeconds} s.',
    );
  }
}
