import 'package:flutter/material.dart';

/// Asks for a folder name and returns it trimmed, or `null` when the dialog
/// is dismissed or the name comes back blank.
///
/// One wording for every "new folder" entry point — the vault home's folder
/// menu, the record editor and the import gate all ask the same question.
Future<String?> promptNewFolderName(
  BuildContext context, {
  String title = 'New folder',
}) {
  final controller = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: controller,
        autofocus: true,
        decoration: const InputDecoration(labelText: 'Folder name'),
        onSubmitted: (value) => Navigator.of(ctx).pop(value),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(controller.text),
          child: const Text('Create'),
        ),
      ],
    ),
  ).then((name) {
    final trimmed = name?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  });
}
