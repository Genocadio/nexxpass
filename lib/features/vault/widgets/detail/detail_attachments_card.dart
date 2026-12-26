part of '../../screens/record_detail_screen.dart';

// Record detail: frosted card wrapper and the attachments card.

/// Frosted glass card wrapper preserving [Card] as the outer widget for test
/// finders and semantics, with high-contrast blurred background and crisp border.
Widget _frostedCard({
  required BuildContext context,
  required Widget child,
  EdgeInsetsGeometry margin = const EdgeInsets.symmetric(vertical: 6),
  BorderRadiusGeometry? borderRadius,
}) {
  final isDark = Theme.of(context).brightness == Brightness.dark;
  final radius =
      (borderRadius as BorderRadius?) ?? BorderRadius.circular(AppRadius.md);
  return Card(
    margin: margin,
    elevation: 0,
    color: Colors.transparent,
    shape: RoundedRectangleBorder(borderRadius: radius),
    clipBehavior: Clip.antiAlias,
    child: Container(
      decoration: BoxDecoration(
        color: isDark
            ? AppPalette.surfaceDark.withValues(alpha: 0.88)
            : Colors.white.withValues(alpha: 0.94),
        borderRadius: radius,
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.16)
              : Colors.black.withValues(alpha: 0.09),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.30 : 0.06),
            blurRadius: 14,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Material(color: Colors.transparent, child: child),
    ),
  );
}

/// The attachments card on the detail screen: one row per file, tap to open
/// (images preview, everything else exports to Downloads).
class _AttachmentsCard extends StatelessWidget {
  final List<rust.AttachmentInfo> attachments;
  final Future<void> Function(rust.AttachmentInfo) onOpen;

  const _AttachmentsCard({required this.attachments, required this.onOpen});

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  IconData _iconForMime(String mime) {
    if (mime.startsWith('image/')) return Icons.image_outlined;
    if (mime == 'application/pdf') return Icons.picture_as_pdf_outlined;
    if (mime.startsWith('text/')) return Icons.description_outlined;
    return Icons.insert_drive_file_outlined;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return _frostedCard(
      context: context,
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.attach_file,
                  size: 18,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Text(
                  'Attachments (${attachments.length})',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            for (final info in attachments)
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: Icon(_iconForMime(info.mime)),
                title: Text(
                  info.filename,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(_formatBytes(info.size.toInt())),
                trailing: const Icon(Icons.open_in_new, size: 18),
                onTap: () => onOpen(info),
              ),
          ],
        ),
      ),
    );
  }
}
