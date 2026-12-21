import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import 'macos_ui_ref_kit.dart';

/// Asks for a folder name and returns it trimmed, or `null` when the dialog
/// is dismissed or the name comes back blank.
Future<String?> promptNewFolderName(
  BuildContext context, {
  String title = 'New Folder',
}) {
  return showDialog<String>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.28),
    builder: (ctx) => _NewFolderDialog(title: title),
  ).then((name) {
    final trimmed = name?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  });
}

class _NewFolderDialog extends StatefulWidget {
  final String title;

  const _NewFolderDialog({required this.title});

  @override
  State<_NewFolderDialog> createState() => _NewFolderDialogState();
}

class _NewFolderDialogState extends State<_NewFolderDialog> {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _submit() {
    final text = _controller.text.trim();
    Navigator.of(context).pop(text.isEmpty ? null : text);
  }

  @override
  Widget build(BuildContext context) {
    return MacosGlassDialog(
      title: widget.title,
      subtitle: 'Enter a name for this folder.',
      icon: CupertinoIcons.folder_badge_plus,
      maxWidth: 380,
      actions: [
        MacosGlassPillButton(
          label: 'Cancel',
          onPressed: () => Navigator.of(context).pop(),
        ),
        MacosGlassPillButton(
          label: 'Create',
          primary: true,
          onPressed: _submit,
        ),
      ],
      child: TextField(
        controller: _controller,
        focusNode: _focusNode,
        autofocus: true,
        decoration: const InputDecoration(
          labelText: 'Folder name',
          hintText: 'e.g. Work, Finance, Travel',
          prefixIcon: Icon(CupertinoIcons.folder, size: 18),
        ),
        onSubmitted: (_) => _submit(),
      ),
    );
  }
}
