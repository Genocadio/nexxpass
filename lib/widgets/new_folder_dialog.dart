import 'dart:ui';
import 'package:flutter/material.dart';

import '../app/tokens.dart';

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
    builder: (ctx) {
      final theme = Theme.of(ctx);
      final dark = theme.brightness == Brightness.dark;
      return BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
        child: AlertDialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 24,
          ),
          backgroundColor: dark
              ? const Color(0xFF14141E).withValues(alpha: 0.88)
              : Colors.white.withValues(alpha: 0.92),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
            side: BorderSide(
              color: dark
                  ? Colors.white.withValues(alpha: 0.20)
                  : Colors.white.withValues(alpha: 0.88),
              width: 1.4,
            ),
          ),
          title: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: (dark ? Colors.white : AppColors.mainBlack)
                      .withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: (dark ? Colors.white : AppColors.mainBlack)
                        .withValues(alpha: 0.12),
                  ),
                ),
                child: Icon(
                  Icons.create_new_folder_outlined,
                  color: dark ? Colors.white : AppColors.mainBlack,
                  size: 22,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 18,
                  letterSpacing: -0.3,
                  color: dark ? Colors.white : AppColors.mainBlack,
                ),
              ),
            ],
          ),
          content: TextField(
            controller: controller,
            autofocus: true,
            style: TextStyle(
              color: dark ? Colors.white : AppColors.mainBlack,
            ),
            decoration: InputDecoration(
              labelText: 'Folder name',
              labelStyle: TextStyle(
                color: dark
                    ? Colors.white60
                    : AppColors.mainBlack.withValues(alpha: 0.6),
              ),
              filled: true,
              fillColor: dark
                  ? Colors.white.withValues(alpha: 0.06)
                  : Colors.black.withValues(alpha: 0.04),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide(
                  color: dark ? Colors.white24 : Colors.black12,
                ),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide(
                  color: dark ? Colors.white24 : Colors.black12,
                ),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: const BorderRadius.all(Radius.circular(14)),
                borderSide: BorderSide(
                  color: dark
                      ? Colors.white.withValues(alpha: 0.7)
                      : AppColors.mainBlack,
                  width: 1.6,
                ),
              ),
            ),
            onSubmitted: (value) => Navigator.of(ctx).pop(value),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(
                'Cancel',
                style: TextStyle(
                  color: dark
                      ? Colors.white70
                      : AppColors.mainBlack.withValues(alpha: 0.7),
                ),
              ),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: dark ? Colors.white : AppColors.mainBlack,
                foregroundColor: dark ? AppColors.mainBlack : Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(
                    color: dark ? Colors.white24 : Colors.transparent,
                  ),
                ),
              ),
              onPressed: () => Navigator.of(ctx).pop(controller.text),
              child: const Text('Create'),
            ),
          ],
        ),
      );
    },
  ).then((name) {
    final trimmed = name?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  });
}
