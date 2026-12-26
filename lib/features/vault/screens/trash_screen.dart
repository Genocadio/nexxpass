import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/errors/vault_errors.dart';
import '../../../core/rust_api.dart' as rust;
import '../../../services/sync/sync_engine.dart';
import '../../../services/vault_service.dart';
import '../../../widgets/desktop_title_bar.dart';
import '../../../widgets/floating_pill_header.dart';
import '../../../widgets/macos_ui_ref_kit.dart';
import '../providers/vault_provider.dart';
import '../../../core/utils/platform_ui.dart';
import '../../../app/tokens.dart';
import '../../../widgets/app_toast.dart';
import '../../../widgets/rounded_spinner.dart';

/// Recently Deleted: records that were moved to the trash and are purged
/// automatically 30 days after deletion.
///
/// Every row can be restored or deleted for good. Restoring refreshes the
/// vault list provider so the record reappears the moment the user goes back.
class TrashScreen extends ConsumerStatefulWidget {
  const TrashScreen({super.key, this.embedded = false, this.onRestored});

  /// Shown as a section of the desktop window, beside the sidebar like
  /// Monitor or Generator: no window chrome of its own and no Back button.
  final bool embedded;

  /// Called after a restore or a purge, so the host can refresh its counts.
  final VoidCallback? onRestored;

  @override
  ConsumerState<TrashScreen> createState() => _TrashScreenState();
}

class _TrashScreenState extends ConsumerState<TrashScreen> {
  List<rust.RecordListItem> _items = [];
  bool _loading = true;
  String? _error;

  /// Rows restored or purged but not yet confirmed by the vault: hidden at
  /// once, put back if the vault refuses.
  final Set<String> _pending = {};
  late final AppLifecycleListener _lifecycle;
  Timer? _retry;
  int _retries = 0;

  @override
  void initState() {
    super.initState();
    _load();
    // A delete or restore on another device lands here while it is open.
    SyncEngine.instance.syncRevisionNotifier.addListener(_onSynced);
    // Coming back to the app also purges anything that aged past 30 days.
    _lifecycle = AppLifecycleListener(onResume: _onSynced);
  }

  @override
  void dispose() {
    SyncEngine.instance.syncRevisionNotifier.removeListener(_onSynced);
    _lifecycle.dispose();
    _retry?.cancel();
    super.dispose();
  }

  void _onSynced() {
    if (mounted) unawaited(_load(quiet: true));
  }

  /// A failed load retries on its own a few times, more slowly each time,
  /// so a transient error clears without the user doing anything.
  void _scheduleRetry() {
    _retry?.cancel();
    if (_retries >= 3) return;
    _retries++;
    _retry = Timer(Duration(seconds: 2 << _retries), () {
      if (mounted) unawaited(_load(quiet: true));
    });
  }

  List<rust.RecordListItem> get _visible =>
      _items.where((i) => !_pending.contains(i.uuid)).toList();

  Future<void> _load({bool quiet = false}) async {
    if (!quiet) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      // Anything past the 30-day window is purged first, so it never shows.
      // Both read the trash list Rust keeps in memory: no vault decrypt.
      final purged = await VaultService.instance.purgeExpiredTrash();
      final items = await VaultService.instance.listTrashedRecords();
      if (!mounted) return;
      _retries = 0;
      setState(() {
        _items = items;
        _loading = false;
        _error = null;
      });
      if (purged > 0) unawaited(_refreshVaultList());
    } catch (e) {
      if (!mounted) return;
      // A quiet reload keeps showing what is already on screen.
      if (quiet && _error == null && !_loading) return;
      setState(() {
        _loading = false;
        _error = e is VaultError ? e.userMessage : 'Could not open the trash.';
      });
      _scheduleRetry();
    }
  }

  Future<void> _refreshVaultList() async {
    try {
      final records = await VaultService.instance.listRecords();
      if (!mounted) return;
      ref.read(recordsProvider.notifier).state = records;
    } catch (_) {}
  }

  Future<void> _restore(rust.RecordListItem item) async {
    // Optimistic: the row leaves at once and comes back if the vault says no.
    setState(() => _pending.add(item.uuid));
    AppToast.snack(
      context,
      SnackBar(content: Text('Restored "${item.title}".')),
    );
    try {
      await VaultService.instance.restoreRecord(item.uuid);
      await _refreshVaultList();
      widget.onRestored?.call();
      if (!mounted) return;
      setState(() {
        _pending.remove(item.uuid);
        _items = _items.where((i) => i.uuid != item.uuid).toList();
      });
    } on VaultError catch (e) {
      if (!mounted) return;
      setState(() => _pending.remove(item.uuid));
      AppToast.snack(context, SnackBar(content: Text(e.userMessage)));
    }
  }

  Future<void> _purge(rust.RecordListItem item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete forever?'),
        content: Text(
          '"${item.title}" and everything attached to it will be deleted '
          'permanently. This cannot be undone.',
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          TextButton.icon(
            onPressed: () => Navigator.of(ctx).pop(false),
            icon: const Icon(Icons.close_rounded, size: 18),
            label: const Text('Cancel', maxLines: 1, softWrap: false),
          ),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            icon: const Icon(Icons.delete_forever_rounded, size: 18),
            label: const Text('Delete', maxLines: 1, softWrap: false),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _pending.add(item.uuid));
    try {
      await VaultService.instance.purgeRecord(item.uuid);
      widget.onRestored?.call();
      if (!mounted) return;
      setState(() {
        _pending.remove(item.uuid);
        _items = _items.where((i) => i.uuid != item.uuid).toList();
      });
    } on VaultError catch (e) {
      if (!mounted) return;
      setState(() => _pending.remove(item.uuid));
      AppToast.snack(context, SnackBar(content: Text(e.userMessage)));
    }
  }

  /// "3 days ago" — a deletion age the user can read at a glance.
  static String _ageLabel(int? trashedAt) {
    if (trashedAt == null) return 'Deleted';
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final days = ((now - trashedAt) / 86400).floor();
    if (days <= 0) return 'Deleted today';
    if (days == 1) return 'Deleted yesterday';
    return 'Deleted $days days ago';
  }

  @override
  Widget build(BuildContext context) {
    // A record deleted anywhere in the app (list, menu bar, extension) shows
    // up here without a refresh.
    ref.listen(recordsProvider, (_, _) => _onSynced());
    final visible = _visible;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isMacOS = isMacOSUi;

    if (isMacOS) {
      final scheme = theme.colorScheme;
      final accent = MacosUiTokens.accentOf(context);
      final pane = MacosFloatingPane(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Stack(
              children: [
                const Positioned.fill(
                  child: DesktopWindowDragRegion(child: SizedBox.expand()),
                ),
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    24,
                    widget.embedded ? 20 : 34,
                    24,
                    10,
                  ),
                  child: Row(
                    children: [
                      if (!widget.embedded) ...[
                        MacosGlassPillButton(
                          label: 'Back',
                          icon: CupertinoIcons.chevron_left,
                          onPressed: () => Navigator.of(context).maybePop(),
                        ),
                        const SizedBox(width: 14),
                      ],
                      Expanded(
                        child: Text(
                          'Recently Deleted',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontSize: 22,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.3,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            Expanded(
              child: _loading
                  ? const Center(child: RoundedSpinner())
                  : _error != null
                  ? _ErrorState(message: _error!, onRetry: _load)
                  : visible.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(32),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              CupertinoIcons.trash,
                              size: 46,
                              color: scheme.onSurfaceVariant,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              'The trash is empty',
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Deleted items stay here for 30 days, then are removed for good.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 13,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(28, 8, 28, 28),
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Text(
                            'Items are permanently deleted 30 days after they were moved to the trash.',
                            style: TextStyle(
                              fontSize: 12,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        MacosSettingsCard(
                          children: [
                            for (var i = 0; i < visible.length; i++)
                              MacosSettingsRow(
                                title: visible[i].title,
                                subtitle:
                                    '${_ageLabel(visible[i].trashedAt)}'
                                    '${visible[i].attachmentCount > 0 ? ' · ${visible[i].attachmentCount} attachment${visible[i].attachmentCount == 1 ? '' : 's'}' : ''}',
                                isLast: i == visible.length - 1,
                                leading: Container(
                                  width: 34,
                                  height: 34,
                                  decoration: BoxDecoration(
                                    borderRadius: AppRadius.radiusSm,
                                    color: accent.withValues(
                                      alpha: isDark ? 0.22 : 0.14,
                                    ),
                                  ),
                                  child: Icon(
                                    CupertinoIcons.trash,
                                    size: 16,
                                    color: accent,
                                  ),
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    MacosGlassPillButton(
                                      label: 'Restore',
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                        vertical: 6,
                                      ),
                                      onPressed: () => _restore(visible[i]),
                                    ),
                                    const SizedBox(width: 6),
                                    IconButton(
                                      tooltip: 'Delete forever',
                                      icon: Icon(
                                        CupertinoIcons.delete,
                                        size: 18,
                                        color: MacosUiTokens.statusRed(isDark),
                                      ),
                                      onPressed: () => _purge(visible[i]),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
            ),
          ],
        ),
      );
      if (widget.embedded) return pane;
      return Scaffold(
        backgroundColor: MacosUiTokens.canvasBackground(isDark),
        body: DecoratedBox(
          decoration: BoxDecoration(
            gradient: MacosUiTokens.windowBackdropGradient(isDark),
          ),
          child: Padding(
            padding: const EdgeInsets.all(MacosUiTokens.windowInset),
            child: pane,
          ),
        ),
      );
    }

    final headerOffset = floatingHeaderTopOffset(context);
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: FloatingPillAppBar(
        title: 'Recently deleted',
        showBackButton: widget.embedded ? false : null,
      ),
      body: _loading
          ? const Center(child: RoundedSpinner())
          : _error != null
          ? _ErrorState(message: _error!, onRetry: _load)
          : RefreshIndicator(
              edgeOffset: headerOffset,
              onRefresh: _load,
              child: visible.isEmpty
                  ? ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: EdgeInsets.only(top: headerOffset),
                      children: [
                        const SizedBox(height: 80),
                        Icon(
                          Icons.delete_outline,
                          size: 56,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(height: 12),
                        Center(
                          child: Text(
                            'The trash is empty',
                            style: theme.textTheme.titleMedium,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 32),
                          child: Text(
                            'Deleted items stay here for 30 days, then are '
                            'removed for good.',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    )
                  : ListView(
                      padding: EdgeInsets.fromLTRB(8, headerOffset, 8, 32),
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                          child: Text(
                            'Items are permanently deleted 30 days after they '
                            'were moved to the trash.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        for (final item in visible)
                          Card(
                            margin: const EdgeInsets.symmetric(vertical: 4),
                            child: ListTile(
                              leading: const Icon(
                                Icons.restore_from_trash_outlined,
                              ),
                              title: Text(
                                item.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                '${_ageLabel(item.trashedAt)}'
                                '${item.attachmentCount > 0 ? ' · ${item.attachmentCount} attachment${item.attachmentCount == 1 ? '' : 's'}' : ''}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  TextButton(
                                    onPressed: () => _restore(item),
                                    child: const Text('Restore'),
                                  ),
                                  IconButton(
                                    tooltip: 'Delete forever',
                                    icon: const Icon(
                                      Icons.delete_forever_outlined,
                                    ),
                                    onPressed: () => _purge(item),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
            ),
      bottomNavigationBar: widget.embedded
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: OutlinedButton.icon(
                  onPressed: () => context.pop(),
                  icon: const Icon(Icons.arrow_back),
                  label: const Text('Back to vault'),
                ),
              ),
            ),
    );
  }
}

class _ErrorState extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  const _ErrorState({required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.error_outline,
              size: 48,
              color: Theme.of(context).colorScheme.error,
            ),
            const SizedBox(height: 16),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              icon: const Icon(Icons.refresh),
              label: const Text('Try again'),
              onPressed: onRetry,
            ),
          ],
        ),
      ),
    );
  }
}
