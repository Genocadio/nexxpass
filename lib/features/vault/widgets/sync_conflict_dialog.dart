import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../../../app/tokens.dart';
import '../../../core/rust/api/core.dart' as rust;
import '../../../services/sync/sync_conflict_service.dart';
import '../../../services/vault_service.dart';
import '../../../widgets/rounded_spinner.dart';

/// Interactive modal dialog displaying a side-by-side field diff comparison
/// between the canonical cloud version of a record and its locally conflicted copy.
class SyncConflictResolutionDialog extends StatefulWidget {
  final SyncConflict conflict;

  const SyncConflictResolutionDialog({super.key, required this.conflict});

  static Future<void> show(BuildContext context, SyncConflict conflict) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => SyncConflictResolutionDialog(conflict: conflict),
    );
  }

  @override
  State<SyncConflictResolutionDialog> createState() =>
      _SyncConflictResolutionDialogState();
}

class _SyncConflictResolutionDialogState
    extends State<SyncConflictResolutionDialog> {
  rust.Record? _currentRecord;
  rust.Record? _conflictedRecord;
  bool _loading = true;
  bool _busy = false;
  bool _showPasswords = false;

  @override
  void initState() {
    super.initState();
    _loadRecords();
  }

  Future<void> _loadRecords() async {
    try {
      final current = await VaultService.instance.getRecord(
        widget.conflict.originalUuid,
      );
      rust.Record? conflicted;
      try {
        conflicted = await VaultService.instance.getRecord(
          widget.conflict.conflictedCopyUuid,
        );
      } catch (_) {}

      if (mounted) {
        setState(() {
          _currentRecord = current;
          _conflictedRecord = conflicted;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 620),
            decoration: BoxDecoration(
              color: isDark
                  ? AppPalette.surfaceDark.withValues(alpha: 0.95)
                  : Colors.white.withValues(alpha: 0.95),
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(
                color: AppColors.warningStrong.withValues(
                  alpha: isDark ? 0.4 : 0.3,
                ),
                width: 1.5,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.4 : 0.1),
                  blurRadius: 24,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: _loading
                ? const Padding(
                    padding: EdgeInsets.all(48),
                    child: Center(child: RoundedSpinner()),
                  )
                : _buildContent(context, theme, isDark),
          ),
        ),
      ),
    );
  }

  Widget _buildContent(BuildContext context, ThemeData theme, bool isDark) {
    final current = _currentRecord;
    final conflicted = _conflictedRecord;

    if (current == null || conflicted == null) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.info_outline,
              size: 48,
              color: AppColors.warningStrong,
            ),
            const SizedBox(height: 12),
            const Text(
              'Conflicted record is no longer available.',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () {
                SyncConflictStore.instance.dismissConflict(
                  widget.conflict.originalUuid,
                );
                Navigator.of(context).pop();
              },
              child: const Text('Dismiss'),
            ),
          ],
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Header
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppColors.warningStrong.withValues(alpha: 0.15),
                  borderRadius: AppRadius.radiusSm,
                ),
                child: const Icon(
                  Icons.sync_problem_rounded,
                  color: AppColors.warningStrong,
                  size: 24,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Sync Conflict Detected',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'This item was modified on another device simultaneously.',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: (isDark ? Colors.white : AppColors.mainBlack)
                            .withValues(alpha: 0.65),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1),

        // Controls
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'FIELD COMPARISON',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1,
                  color: theme.colorScheme.primary,
                ),
              ),
              TextButton.icon(
                onPressed: () =>
                    setState(() => _showPasswords = !_showPasswords),
                icon: Icon(
                  _showPasswords
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 16,
                ),
                label: Text(
                  _showPasswords ? 'Hide Passwords' : 'Reveal Passwords',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
        ),

        // Side-by-side diff list
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Column(
              children: [
                _buildDiffRow(
                  label: 'Title',
                  currentVal: current.title,
                  conflictedVal: conflicted.title,
                  isDark: isDark,
                ),
                _buildDiffRow(
                  label: 'Username',
                  currentVal: current.login?.username ?? '',
                  conflictedVal: conflicted.login?.username ?? '',
                  isDark: isDark,
                ),
                _buildDiffRow(
                  label: 'Password',
                  currentVal: _showPasswords
                      ? (current.login?.password ?? '')
                      : '••••••••',
                  conflictedVal: _showPasswords
                      ? (conflicted.login?.password ?? '')
                      : '••••••••',
                  isDark: isDark,
                  isSensitive: true,
                ),
                _buildDiffRow(
                  label: 'Website URL',
                  currentVal: current.url ?? '',
                  conflictedVal: conflicted.url ?? '',
                  isDark: isDark,
                ),
                _buildDiffRow(
                  label: 'Notes',
                  currentVal: current.notes ?? '',
                  conflictedVal: conflicted.notes ?? '',
                  isDark: isDark,
                ),
              ],
            ),
          ),
        ),

        const Divider(height: 1),

        // Actions
        Padding(
          padding: const EdgeInsets.all(16),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.end,
            children: [
              OutlinedButton(
                onPressed: _busy
                    ? null
                    : () async {
                        setState(() => _busy = true);
                        await SyncConflictStore.instance.resolveKeepBoth(
                          widget.conflict,
                        );
                        if (context.mounted) Navigator.of(context).pop();
                      },
                child: const Text('Keep Both'),
              ),
              OutlinedButton(
                onPressed: _busy
                    ? null
                    : () async {
                        setState(() => _busy = true);
                        await SyncConflictStore.instance.resolveKeepConflicted(
                          widget.conflict,
                        );
                        if (context.mounted) Navigator.of(context).pop();
                      },
                child: const Text('Keep Conflicted Copy'),
              ),
              FilledButton(
                onPressed: _busy
                    ? null
                    : () async {
                        setState(() => _busy = true);
                        await SyncConflictStore.instance.resolveKeepCurrent(
                          widget.conflict,
                        );
                        if (context.mounted) Navigator.of(context).pop();
                      },
                child: const Text('Keep Cloud Version'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildDiffRow({
    required String label,
    required String currentVal,
    required String conflictedVal,
    required bool isDark,
    bool isSensitive = false,
  }) {
    final differs = currentVal != conflictedVal;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: differs
            ? AppColors.warningStrong.withValues(alpha: isDark ? 0.12 : 0.08)
            : (isDark ? Colors.white10 : Colors.black.withValues(alpha: 0.04)),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(
          color: differs
              ? AppColors.warningStrong.withValues(alpha: 0.35)
              : Colors.transparent,
          width: 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  color: differs ? AppColors.warningStrong : Colors.grey,
                ),
              ),
              if (differs) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.warningStrong.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: const Text(
                    'MODIFIED',
                    style: TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.bold,
                      color: AppColors.warningStrong,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Cloud (Current):',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        color: Colors.grey.shade600,
                      ),
                    ),
                    Text(
                      currentVal.isEmpty ? '—' : currentVal,
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'This Device (Copy):',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        color: Colors.grey.shade600,
                      ),
                    ),
                    Text(
                      conflictedVal.isEmpty ? '—' : conflictedVal,
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
