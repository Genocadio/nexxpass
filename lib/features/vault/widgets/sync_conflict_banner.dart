import 'package:material_ui/material_ui.dart';

import '../../../services/sync/sync_conflict_service.dart';
import 'sync_conflict_dialog.dart';
import '../../../app/tokens.dart';

/// Prominent banner shown while any sync conflict copy is unresolved.
///
/// Tapping the banner opens the side-by-side resolution dialog. Unresolved
/// conflicts are never auto-evicted, so this banner remains until the user
/// resolves each one.
class SyncConflictBanner extends StatelessWidget {
  const SyncConflictBanner({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<List<SyncConflict>>(
      valueListenable: SyncConflictStore.instance.conflictsNotifier,
      builder: (context, conflicts, _) {
        if (conflicts.isEmpty) return const SizedBox.shrink();
        final count = conflicts.length;
        final label = count == 1
            ? '1 item has a sync conflict'
            : '$count items have a sync conflict';
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Material(
            color: AppColors.warningStrong.withValues(alpha: 0.18),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.md),
              side: BorderSide(
                color: AppColors.warningStrong.withValues(alpha: 0.45),
              ),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(AppRadius.md),
              onTap: () =>
                  SyncConflictResolutionDialog.show(context, conflicts.first),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.sync_problem_rounded,
                      color: AppColors.warningStrong,
                      size: 20,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        label,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    const Text(
                      'Review',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: AppColors.warningStrong,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
