import 'package:material_ui/material_ui.dart';

import '../../../widgets/rounded_spinner.dart';

/// Android: picks an installed app (or takes a typed package ID) for the
/// blocklist. Returns the package ID, or null when cancelled.
class BlockAppPickerDialog extends StatefulWidget {
  final Future<List<Map<String, String>>> installedAppsFuture;
  final List<String> alreadyBlocked;

  const BlockAppPickerDialog({
    super.key,
    required this.installedAppsFuture,
    required this.alreadyBlocked,
  });

  static final RegExp _packageNamePattern = RegExp(
    r'^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)+$',
  );

  @override
  State<BlockAppPickerDialog> createState() => _BlockAppPickerDialogState();
}

class _BlockAppPickerDialogState extends State<BlockAppPickerDialog> {
  final _controller = TextEditingController();
  String _query = '';
  String? _validationError;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submitManual() {
    final normalized = _controller.text.trim().toLowerCase();
    if (!BlockAppPickerDialog._packageNamePattern.hasMatch(normalized)) {
      setState(() {
        _validationError = 'Enter a valid package ID (e.g. com.app.name)';
      });
      return;
    }
    Navigator.of(context).pop(normalized);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Block an app'),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _controller,
              autofocus: true,
              decoration: InputDecoration(
                labelText: 'App name or package ID',
                hintText: 'e.g. com.example.bank',
                errorText: _validationError,
                prefixIcon: const Icon(Icons.search_rounded, size: 20),
                isDense: true,
              ),
              onChanged: (value) {
                setState(() {
                  _query = value.trim().toLowerCase();
                  _validationError = null;
                });
              },
              onSubmitted: (_) => _submitManual(),
            ),
            const SizedBox(height: 12),
            FutureBuilder<List<Map<String, String>>>(
              future: widget.installedAppsFuture,
              builder: (context, snapshot) {
                final apps = snapshot.data ?? const [];
                final filtered = apps
                    .where((app) {
                      final pkg = (app['packageName'] ?? '').toLowerCase();
                      final label = (app['label'] ?? '').toLowerCase();
                      if (widget.alreadyBlocked.contains(pkg)) return false;
                      if (_query.isEmpty) return true;
                      return label.contains(_query) || pkg.contains(_query);
                    })
                    .take(25)
                    .toList();

                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Center(
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: RoundedSpinner(strokeWidth: 2),
                      ),
                    ),
                  );
                }
                if (filtered.isEmpty) {
                  return Text(
                    'Enter an Android package ID above (e.g. com.example.app) and tap Exclude.',
                    style: Theme.of(context).textTheme.bodySmall,
                  );
                }
                return ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 220),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: filtered.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final app = filtered[index];
                      final pkg = app['packageName'] ?? '';
                      final label = app['label'] ?? pkg;
                      return ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          pkg,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        trailing: const Icon(
                          Icons.add_circle_outline_rounded,
                          size: 20,
                        ),
                        onTap: () => Navigator.of(context).pop(pkg),
                      );
                    },
                  ),
                );
              },
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submitManual, child: const Text('Block')),
      ],
    );
  }
}
