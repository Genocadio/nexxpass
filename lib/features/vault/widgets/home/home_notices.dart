part of '../../screens/vault_home_screen.dart';

// Vault home: notices (floating card, toast, macOS popover, system
// notifications).

extension _VaultHomeNotices on _VaultHomeScreenState {
  void _showFloatingNoticeCard({bool autoCollapse = false}) {
    _noticeAutoCollapseTimer?.cancel();
    if (!mounted) return;
    _setState(() => _noticeCardVisible = true);
    if (autoCollapse) {
      _noticeAutoCollapseTimer = Timer(const Duration(seconds: 5), () {
        if (!mounted) return;
        _setState(() => _noticeCardVisible = false);
      });
    }
  }

  void _hideFloatingNoticeCard() {
    _noticeAutoCollapseTimer?.cancel();
    if (!mounted || !_noticeCardVisible) return;
    _setState(() => _noticeCardVisible = false);
  }

  List<_HomeNotice> _collectHomeNotices(
    List<SyncConflict> conflicts,
    SyncState syncState,
    String? syncError,
  ) {
    final notices = <_HomeNotice>[];
    if (conflicts.isNotEmpty) {
      final count = conflicts.length;
      notices.add(
        _HomeNotice(
          id: 'sync_conflicts',
          title: count == 1
              ? '1 item has a sync conflict'
              : '$count items have a sync conflict',
          subtitle: 'Tap Review to resolve without losing edits.',
          icon: Icons.sync_problem_rounded,
          color: AppColors.warningStrong,
          actionLabel: 'Review',
          onAction: () {
            _hideFloatingNoticeCard();
            SyncConflictResolutionDialog.show(context, conflicts.first);
          },
        ),
      );
    }

    if (syncState == SyncState.error &&
        syncError != null &&
        syncError.trim().isNotEmpty) {
      notices.add(
        _HomeNotice(
          id: 'sync_error:$syncError',
          title: 'Sync needs attention',
          subtitle: syncError,
          icon: Icons.cloud_off_rounded,
          color: Theme.of(context).colorScheme.error,
          actionLabel: 'Retry',
          onAction: () {
            _hideFloatingNoticeCard();
            unawaited(SyncEngine.instance.triggerSync(silent: false));
          },
        ),
      );
    }

    final urgent = _expiring.where((e) => e.daysLeft <= 30).toList();
    if (urgent.isNotEmpty) {
      final expired = urgent.where((i) => i.daysLeft < 0).length;
      final soon = urgent.length - expired;
      final expiryId = 'expiry:${urgent.length}:$expired:$soon';
      final parts = <String>[
        if (expired > 0) '$expired already expired',
        if (soon > 0) '$soon expiring within 30 days',
      ];
      notices.add(
        _HomeNotice(
          id: expiryId,
          title:
              '${urgent.length} card or document reminder${urgent.length == 1 ? '' : 's'}',
          subtitle: parts.join(', '),
          icon: Icons.event_busy_outlined,
          color: expired > 0
              ? Theme.of(context).colorScheme.error
              : AppColors.warningStrong,
          actionLabel: 'Review',
          onAction: () {
            _hideFloatingNoticeCard();
            _clearMonitorSearch();
            _setState(() {
              _currentTab = _HomeTab.monitor;
              _monitorCategory = _MonitorCategory.expiring;
              _selectedMonitorRecordUuid = null;
            });
            _loadMonitorData(ref.read(recordsProvider));
          },
        ),
      );
    }
    return notices;
  }

  void _syncNoticeToastState(List<_HomeNotice> notices) {
    final signature = notices.map((n) => '${n.id}|${n.title}').join(';;');
    if (notices.isEmpty) {
      if (_lastNoticeSignature.isNotEmpty || _noticeCardVisible) {
        _lastNoticeSignature = '';
        _noticeAutoCollapseTimer?.cancel();
        if (_noticeCardVisible) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            _setState(() => _noticeCardVisible = false);
          });
        }
      }
      return;
    }
    if (signature != _lastNoticeSignature) {
      _lastNoticeSignature = signature;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _dashboardSearchExpanded) return;
        _showFloatingNoticeCard(autoCollapse: true);
      });
    }
  }

  Widget _buildNotificationPillButton({
    required ColorScheme scheme,
    required Color dotColor,
    required bool isOpen,
    required VoidCallback onTap,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final skipBlur = !kIsWeb && Platform.isAndroid;
    final btn = Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: isDark
            ? AppPalette.surfaceDark.withValues(alpha: skipBlur ? 0.94 : 0.82)
            : Colors.white.withValues(alpha: skipBlur ? 0.96 : 0.90),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: isOpen
              ? dotColor.withValues(alpha: 0.65)
              : (isDark
                    ? Colors.white.withValues(alpha: 0.16)
                    : Colors.black.withValues(alpha: 0.10)),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.08),
            blurRadius: skipBlur ? 4 : 14,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.lg),
          onTap: onTap,
          child: Tooltip(
            message: isOpen ? 'Hide notices' : 'Show notices',
            child: Stack(
              alignment: Alignment.center,
              children: [
                Icon(
                  isOpen
                      ? Icons.notifications_rounded
                      : Icons.notifications_none_rounded,
                  size: 20,
                  color: isDark ? Colors.white : AppColors.mainBlack,
                ),
                Positioned(
                  top: 10,
                  right: 11,
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: dotColor,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: isDark ? AppPalette.surfaceDark : Colors.white,
                        width: 1.3,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: skipBlur
          ? btn
          : BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
              child: btn,
            ),
    );
  }

  /// macOS: a notice that arrives while NexxPass is in the background becomes
  /// a system notification; one that clears takes its notification with it.
  void _syncSystemNotices(List<_HomeNotice> notices) {
    if (!isMacOSUi || !SettingsStore.systemNotices) return;
    final ids = {for (final n in notices) n.id};
    for (final gone in _systemNoticeIds.difference(ids).toList()) {
      _systemNoticeIds.remove(gone);
      unawaited(PlatformService.clearSystemNotice(gone));
    }
    final active =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    for (final n in notices) {
      if (_systemNoticeIds.add(n.id) && !active) {
        unawaited(
          PlatformService.postSystemNotice(
            id: n.id,
            title: n.title,
            body: n.subtitle ?? '',
          ),
        );
      }
    }
  }

  /// macOS toolbar: a bell that appears only while there is a notice, with
  /// a dot in the notice's colour. Opens the notices under it.
  Widget _buildMacNoticesButton(bool isDark, {double size = 36}) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        SyncConflictStore.instance.conflictsNotifier,
        SyncEngine.instance.stateNotifier,
        SyncEngine.instance.lastErrorNotifier,
      ]),
      builder: (context, _) {
        final notices = _collectHomeNotices(
          SyncConflictStore.instance.conflictsNotifier.value,
          SyncEngine.instance.stateNotifier.value,
          SyncEngine.instance.lastErrorNotifier.value,
        );
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _syncSystemNotices(notices);
        });
        if (notices.isEmpty) return const SizedBox.shrink();
        final scheme = Theme.of(context).colorScheme;
        final dot = notices.any((n) => n.color == scheme.error)
            ? scheme.error
            : AppColors.warningStrong;
        return Padding(
          padding: const EdgeInsets.only(right: 4),
          child: Tooltip(
            message: notices.length == 1
                ? '1 notice'
                : '${notices.length} notices',
            child: Builder(
              builder: (anchorContext) => InkWell(
                onTap: () => _showMacNoticesPopover(anchorContext, notices),
                borderRadius: AppRadius.radiusSm,
                child: Container(
                  width: size,
                  height: size,
                  decoration: BoxDecoration(
                    borderRadius: AppRadius.radiusSm,
                    color: MacosUiTokens.pillFill(isDark),
                    border: Border.all(color: MacosUiTokens.paneBorder(isDark)),
                  ),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Icon(
                        Icons.notifications_none_rounded,
                        size: size * 0.5,
                        color: scheme.onSurface,
                      ),
                      Positioned(
                        top: size * 0.2,
                        right: size * 0.22,
                        child: Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: dot,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  void _showMacNoticesPopover(
    BuildContext anchorContext,
    List<_HomeNotice> notices,
  ) {
    final box = anchorContext.findRenderObject() as RenderBox?;
    if (box == null) return;
    final origin = box.localToGlobal(Offset.zero);
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: isDark ? 0.18 : 0.06),
      builder: (dialogContext) {
        // A notice's action closes the popover before it runs.
        final inPopover = [
          for (final n in notices)
            _HomeNotice(
              id: n.id,
              title: n.title,
              subtitle: n.subtitle,
              icon: n.icon,
              color: n.color,
              actionLabel: n.actionLabel,
              onAction: () {
                Navigator.of(dialogContext).pop();
                n.onAction();
              },
            ),
        ];
        final screen = MediaQuery.sizeOf(dialogContext);
        const cardWidth = 340.0;
        final left = origin.dx.clamp(8.0, screen.width - cardWidth - 8);
        // The bell sits in the sidebar's bottom corner: the notices open
        // upward from it, left edges lined up.
        final below = origin.dy < screen.height / 2;
        return Stack(
          children: [
            Positioned(
              left: left,
              width: cardWidth,
              top: below ? origin.dy + box.size.height + 6 : null,
              bottom: below ? null : screen.height - origin.dy + 6,
              child: _buildFloatingNoticeCard(scheme, inPopover),
            ),
          ],
        );
      },
    );
  }

  Widget _buildFloatingNoticeCard(
    ColorScheme scheme,
    List<_HomeNotice> notices,
  ) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final skipBlur = !kIsWeb && Platform.isAndroid;
    final accent = notices.any((n) => n.color == scheme.error)
        ? scheme.error
        : AppColors.warningStrong;

    final card = Container(
      decoration: BoxDecoration(
        color: isDark
            ? AppPalette.surfaceDark.withValues(alpha: skipBlur ? 0.96 : 0.88)
            : Colors.white.withValues(alpha: skipBlur ? 0.98 : 0.94),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: accent.withValues(alpha: isDark ? 0.45 : 0.35),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.45 : 0.14),
            blurRadius: skipBlur ? 10 : 22,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < notices.length; i++) ...[
              if (i > 0)
                Divider(
                  height: 14,
                  thickness: 0.8,
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.08)
                      : Colors.black.withValues(alpha: 0.07),
                ),
              _buildFloatingNoticeRow(theme, isDark, notices[i]),
            ],
          ],
        ),
      ),
    );

    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: skipBlur
          ? card
          : BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
              child: card,
            ),
    );
  }

  Widget _buildFloatingNoticeRow(
    ThemeData theme,
    bool isDark,
    _HomeNotice notice,
  ) {
    return Row(
      children: [
        Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: notice.color.withValues(alpha: isDark ? 0.20 : 0.12),
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
          child: Icon(notice.icon, size: 18, color: notice.color),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                notice.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                ),
              ),
              if (notice.subtitle != null && notice.subtitle!.isNotEmpty)
                Text(
                  notice.subtitle!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: 11.5,
                    color: isDark ? Colors.white70 : Colors.black54,
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(width: 6),
        TextButton(
          style: TextButton.styleFrom(
            foregroundColor: notice.color,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            minimumSize: Size.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: notice.onAction,
          child: Text(
            notice.actionLabel,
            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
          ),
        ),
        IconButton(
          icon: const Icon(Icons.close_rounded, size: 17),
          color: isDark ? Colors.white54 : Colors.black45,
          tooltip: 'Minimize to notifications',
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
          onPressed: _hideFloatingNoticeCard,
        ),
      ],
    );
  }
}

/// The vault tab's expiry alert: one tap takes the user to the monitor,
/// where the items themselves are listed.
/// A compact notice/warning surfaced via the mobile home notification pill
/// and floating notice card.
class _HomeNotice {
  final String id;
  final String title;
  final String? subtitle;
  final IconData icon;
  final Color color;
  final String actionLabel;
  final VoidCallback onAction;

  const _HomeNotice({
    required this.id,
    required this.title,
    this.subtitle,
    required this.icon,
    required this.color,
    required this.actionLabel,
    required this.onAction,
  });
}
