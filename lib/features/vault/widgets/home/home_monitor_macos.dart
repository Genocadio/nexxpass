part of '../../screens/vault_home_screen.dart';

// Vault home: the macOS password-health tab.

extension _VaultHomeMonitorMacos on _VaultHomeScreenState {
  Widget _buildMacosUiRefMonitorTab({
    required BuildContext context,
    required rust.PasswordHealth? health,
    required bool hasRecords,
    required int score,
    required String scoreLabel,
    required Color scoreColor,
    required int totalIssues,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final accent = MacosUiTokens.accent(isDark);
    final allRecords = ref.watch(recordsProvider);

    if (!hasRecords) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(36),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                CupertinoIcons.shield,
                size: 48,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 14),
              Text(
                'Nothing to monitor yet',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Add logins to your vault to audit password strength, reuse, and expiring items.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      );
    }

    if (_loadingMonitor && health == null) {
      return const Center(child: RoundedSpinner());
    }

    final leakedCount = _breachedRecords.length;
    final weakCount = health?.weak.length ?? 0;
    final reusedCount = health?.reusedCount ?? 0;
    final staleCount = _staleLogins.length;
    final expiringCount = _expiring.length;
    final noTwoFactorCount = health?.noTwoFactor ?? 0;
    final actionableCount = _uniqueFlaggedUuids(health).length;
    final totalItems = allRecords.length;
    final healthyCount = (totalItems - actionableCount).clamp(0, totalItems);

    void openRecord(String uuid) {
      _setState(() {
        _currentTab = _HomeTab.vault;
        _desktopScope = 'all';
        _currentFolder = null;
        _selectedRecordUuid = uuid;
      });
    }

    final entries =
        <
          ({
            String uuid,
            String title,
            String subtitle,
            String statusLabel,
            String actionLabel,
            bool primaryAction,
            Color color,
            IconData icon,
            int severity,
            int? strengthLevel,
          })
        >[];

    final redTone = MacosUiTokens.statusRed(isDark);
    final amberTone = MacosUiTokens.statusAmber(isDark);
    final purpleTone = MacosUiTokens.statusPurple(isDark);
    final tealTone = MacosUiTokens.statusTeal(isDark);
    final greenTone = MacosUiTokens.statusGreen(isDark);

    final activeFilter = _monitorCategory;
    if (activeFilter == null || activeFilter == _MonitorCategory.leaked) {
      for (final item in _breachedRecords) {
        final countLabel = item.breachCount == 1
            ? '1 data breach'
            : '${_formatBreachCount(item.breachCount)} data breaches';
        entries.add((
          uuid: item.uuid,
          title: item.title,
          subtitle:
              '${item.username.isNotEmpty ? "${item.username} · " : ""}seen in $countLabel',
          statusLabel: 'Leaked',
          actionLabel: 'Change',
          primaryAction: true,
          color: redTone,
          icon: CupertinoIcons.exclamationmark_shield_fill,
          severity: 5,
          strengthLevel: 1,
        ));
      }
    }

    if (health != null &&
        (activeFilter == null || activeFilter == _MonitorCategory.weak)) {
      for (final item in health.weak) {
        entries.add((
          uuid: item.uuid,
          title: item.title,
          subtitle:
              '${item.username.isNotEmpty ? "${item.username} · " : ""}${item.crackTime.isNotEmpty ? item.crackTime : "Weak password"}',
          statusLabel: 'Weak',
          actionLabel: 'Strengthen',
          primaryAction: true,
          color: amberTone,
          icon: CupertinoIcons.lock,
          severity: 4,
          strengthLevel: 1,
        ));
      }
    }

    if (health != null &&
        (activeFilter == null || activeFilter == _MonitorCategory.reused)) {
      for (final group in health.reused) {
        for (final item in group.items) {
          entries.add((
            uuid: item.uuid,
            title: item.title,
            subtitle:
                '${item.username.isNotEmpty ? "${item.username} · " : ""}same password on ${group.items.length} accounts',
            statusLabel: 'Reused',
            actionLabel: 'Review',
            primaryAction: false,
            color: purpleTone,
            icon: CupertinoIcons.doc_on_doc,
            severity: 3,
            strengthLevel: 2,
          ));
        }
      }
    }

    if (activeFilter == null || activeFilter == _MonitorCategory.expiring) {
      for (final item in _expiring) {
        entries.add((
          uuid: item.uuid,
          title: item.title,
          subtitle:
              '${_expiryKindLabel(item.kind)} · ${item.daysLeft < 0 ? "expired" : "expires"} ${item.expiresOn}',
          statusLabel: 'Expiring',
          actionLabel: 'Renew',
          primaryAction: item.daysLeft < 0,
          color: redTone,
          icon: CupertinoIcons.calendar,
          severity: item.daysLeft < 0 ? 4 : 2,
          strengthLevel: null,
        ));
      }
    }

    if (activeFilter == null || activeFilter == _MonitorCategory.stale) {
      for (final item in _staleLogins) {
        entries.add((
          uuid: item.uuid,
          title: item.title,
          subtitle: item.username.isNotEmpty
              ? '${item.username} · unchanged for 90+ days'
              : 'Unchanged for 90+ days',
          statusLabel: 'Old',
          actionLabel: 'Rotate',
          primaryAction: false,
          color: tealTone,
          icon: CupertinoIcons.clock,
          severity: 1,
          strengthLevel: 3,
        ));
      }
    }

    final q = _monitorSearchQuery.trim().toLowerCase();
    final filteredEntries = entries.where((e) {
      if (q.isEmpty) return true;
      return e.title.toLowerCase().contains(q) ||
          e.subtitle.toLowerCase().contains(q) ||
          e.statusLabel.toLowerCase().contains(q);
    }).toList();

    if (_monitorSortByName) {
      filteredEntries.sort(
        (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
      );
    } else {
      filteredEntries.sort((a, b) => b.severity.compareTo(a.severity));
    }

    Widget summaryCard({required Widget child}) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        decoration: BoxDecoration(
          color: MacosUiTokens.pillFill(isDark),
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(color: MacosUiTokens.paneBorder(isDark)),
        ),
        child: child,
      );
    }

    Widget legendDot(Color color, String label, int count) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(shape: BoxShape.circle, color: color),
          ),
          const SizedBox(width: 5),
          Text(
            '$label ',
            style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
          ),
          Text(
            '$count',
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
        ],
      );
    }

    final scoreCard = summaryCard(
      child: Row(
        children: [
          SizedBox(
            width: 60,
            height: 60,
            child: Stack(
              alignment: Alignment.center,
              children: [
                SizedBox(
                  width: 56,
                  height: 56,
                  child: RoundedSpinner(
                    value: (score / 100).clamp(0.0, 1.0),
                    strokeWidth: 6.5,
                    strokeCap: StrokeCap.round,
                    backgroundColor: isDark
                        ? Colors.white.withValues(alpha: 0.12)
                        : Colors.black.withValues(alpha: 0.08),
                    valueColor: AlwaysStoppedAnimation(scoreColor),
                  ),
                ),
                Text(
                  '$score',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Vault score: $scoreLabel',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  totalIssues == 0
                      ? 'All credentials look strong'
                      : '$totalIssues security items to review',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    for (var i = 0; i < 6; i++) ...[
                      if (i > 0) const SizedBox(width: 4),
                      Expanded(
                        child: Container(
                          height: 10.0 + (i * 2.5),
                          decoration: BoxDecoration(
                            color: i == 5
                                ? accent
                                : accent.withValues(
                                    alpha: isDark ? 0.25 : 0.20,
                                  ),
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );

    final totalBarWeight = math.max(
      1,
      leakedCount +
          weakCount +
          reusedCount +
          expiringCount +
          staleCount +
          healthyCount,
    );
    final breakdownCard = summaryCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Health breakdown',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              Text(
                '$actionableCount flagged of $totalItems items',
                style: TextStyle(
                  fontSize: 11.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.sm),
            child: SizedBox(
              height: 8,
              child: Row(
                children: [
                  if (leakedCount + expiringCount > 0)
                    Expanded(
                      flex: leakedCount + expiringCount,
                      child: Container(color: redTone),
                    ),
                  if (weakCount > 0)
                    Expanded(
                      flex: weakCount,
                      child: Container(color: amberTone),
                    ),
                  if (reusedCount > 0)
                    Expanded(
                      flex: reusedCount,
                      child: Container(color: purpleTone),
                    ),
                  if (staleCount > 0)
                    Expanded(
                      flex: staleCount,
                      child: Container(color: tealTone),
                    ),
                  if (healthyCount > 0 || actionableCount == 0)
                    Expanded(
                      flex: healthyCount > 0 ? healthyCount : totalBarWeight,
                      child: Container(color: greenTone),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 12,
            runSpacing: 6,
            children: [
              legendDot(redTone, 'Leaked', leakedCount),
              legendDot(amberTone, 'Weak', weakCount),
              legendDot(purpleTone, 'Reused', reusedCount),
              legendDot(
                redTone.withValues(alpha: 0.72),
                'Expiring',
                expiringCount,
              ),
              legendDot(tealTone, 'Old', staleCount),
            ],
          ),
        ],
      ),
    );

    return Material(
      color: Colors.transparent,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxW = constraints.maxWidth;
          final isTight = maxW < 560;
          final stackCards = maxW < 680;
          final hPad = isTight ? 18.0 : 32.0;

          return ListView(
            padding: EdgeInsets.fromLTRB(hPad, 14, hPad, 28),
            children: [
              // Header row: Password Monitor + circular refresh + Scan Now pill
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Password Monitor',
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontSize: isTight ? 20 : 24,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.3,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _breachScanHadErrors
                              ? 'Local audit ready · background breach check retries automatically'
                              : _lastBreachScan != null
                              ? 'Auto background monitoring active · $leakedCount leaked (k-Anonymity)'
                              : 'Auto background audit & zero-knowledge breach monitor active',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (!isTight)
                    Tooltip(
                      message: 'Refresh local audit',
                      child: InkWell(
                        onTap: _loadingMonitor
                            ? null
                            : () => _loadMonitorData(ref.read(recordsProvider)),
                        customBorder: const RoundedRectangleBorder(
                          borderRadius: AppRadius.radiusSm,
                        ),
                        child: Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            borderRadius: AppRadius.radiusSm,
                            color: MacosUiTokens.pillFill(isDark),
                            border: Border.all(
                              color: MacosUiTokens.paneBorder(isDark),
                            ),
                          ),
                          child: Icon(
                            CupertinoIcons.refresh,
                            size: 16,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 16),

              // 2-card summary row (side-by-side on wide, stacked in Split View)
              if (stackCards) ...[
                scoreCard,
                const SizedBox(height: 10),
                breakdownCard,
              ] else
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 5, child: scoreCard),
                    const SizedBox(width: 12),
                    Expanded(flex: 7, child: breakdownCard),
                  ],
                ),
              const SizedBox(height: 14),

              // Search pill + Sort pill
              Row(
                children: [
                  Expanded(
                    child: MacosSearchPill(
                      controller: _monitorSearchController,
                      focusNode: _monitorSearchFocusNode,
                      hintText: 'Search flagged items',
                      onChanged: (v) =>
                          _setState(() => _monitorSearchQuery = v),
                      onClear: () {
                        _monitorSearchController.clear();
                        _setState(() => _monitorSearchQuery = '');
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  MacosGlassPillButton(
                    label: _monitorSortByName ? 'Sort: Name' : 'Sort: Severity',
                    onPressed: () => _setState(
                      () => _monitorSortByName = !_monitorSortByName,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // Filter chips
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  MacosChoiceChip(
                    label: 'Flagged $actionableCount',
                    selected: _monitorCategory == null,
                    onTap: () => _setState(() => _monitorCategory = null),
                  ),
                  MacosChoiceChip(
                    label: 'Leaked $leakedCount',
                    selected: _monitorCategory == _MonitorCategory.leaked,
                    onTap: () => _setState(
                      () => _monitorCategory = _MonitorCategory.leaked,
                    ),
                  ),
                  MacosChoiceChip(
                    label: 'Weak $weakCount',
                    selected: _monitorCategory == _MonitorCategory.weak,
                    onTap: () => _setState(
                      () => _monitorCategory = _MonitorCategory.weak,
                    ),
                  ),
                  MacosChoiceChip(
                    label: 'Reused $reusedCount',
                    selected: _monitorCategory == _MonitorCategory.reused,
                    onTap: () => _setState(
                      () => _monitorCategory = _MonitorCategory.reused,
                    ),
                  ),
                  MacosChoiceChip(
                    label: 'Expiring $expiringCount',
                    selected: _monitorCategory == _MonitorCategory.expiring,
                    onTap: () => _setState(
                      () => _monitorCategory = _MonitorCategory.expiring,
                    ),
                  ),
                  MacosChoiceChip(
                    label: 'Old $staleCount',
                    selected: _monitorCategory == _MonitorCategory.stale,
                    onTap: () => _setState(
                      () => _monitorCategory = _MonitorCategory.stale,
                    ),
                  ),
                  MacosChoiceChip(
                    label: 'No 2FA $noTwoFactorCount',
                    selected: _monitorCategory == _MonitorCategory.noTwoFactor,
                    onTap: () => _setState(
                      () => _monitorCategory = _MonitorCategory.noTwoFactor,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),

              if (_monitorCategory == _MonitorCategory.noTwoFactor) ...[
                summaryCard(
                  child: Row(
                    children: [
                      Icon(
                        CupertinoIcons.shield_lefthalf_fill,
                        size: 24,
                        color: accent,
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Text(
                          noTwoFactorCount == 0
                              ? 'All logins have 2FA configured.'
                              : '$noTwoFactorCount logins do not have a two-factor authenticator code yet. Open any login and click "Add two-factor authenticator…" to enable it.',
                          style: TextStyle(
                            fontSize: 13,
                            color: scheme.onSurface,
                            height: 1.4,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ] else if (filteredEntries.isEmpty) ...[
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 32),
                  child: Center(
                    child: Column(
                      children: [
                        Icon(
                          CupertinoIcons.checkmark_shield_fill,
                          size: 38,
                          color: AppColors.success,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          _monitorSearchQuery.isNotEmpty
                              ? 'No matching items'
                              : 'No issues in this category',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurface,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ] else ...[
                // Column headers
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 2, 4, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Item',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 82,
                        child: Text(
                          'Status',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      if (!isTight)
                        SizedBox(
                          width: 96,
                          child: Text(
                            'Score',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      SizedBox(
                        width: 108,
                        child: Text(
                          'Action',
                          textAlign: TextAlign.right,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: MacosUiTokens.hairline(isDark)),
                for (final item in filteredEntries)
                  InkWell(
                    onTap: () => openRecord(item.uuid),
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        vertical: 10,
                        horizontal: 4,
                      ),
                      decoration: BoxDecoration(
                        border: Border(
                          bottom: BorderSide(
                            color: MacosUiTokens.hairline(isDark),
                          ),
                        ),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(
                              borderRadius: AppRadius.radiusSm,
                              color: item.color,
                            ),
                            child: Icon(
                              item.icon,
                              size: 16,
                              color: Colors.white,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  formatRecordTitle(item.title),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: scheme.onSurface,
                                  ),
                                ),
                                Text(
                                  item.subtitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 82,
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: item.color.withValues(
                                    alpha: isDark ? 0.22 : 0.14,
                                  ),
                                  borderRadius: BorderRadius.circular(
                                    AppRadius.sm,
                                  ),
                                ),
                                child: Text(
                                  item.statusLabel,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: isDark
                                        ? item.color.withValues(alpha: 0.95)
                                        : item.color,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          if (!isTight)
                            SizedBox(
                              width: 96,
                              child: item.strengthLevel != null
                                  ? Padding(
                                      padding: const EdgeInsets.only(right: 16),
                                      child: MacosStrengthSegments(
                                        score: item.strengthLevel!,
                                        compact: true,
                                      ),
                                    )
                                  : Text(
                                      '—',
                                      style: TextStyle(
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ),
                            ),
                          SizedBox(
                            width: 108,
                            child: Align(
                              alignment: Alignment.centerRight,
                              child: item.primaryAction
                                  ? FilledButton(
                                      onPressed: () => openRecord(item.uuid),
                                      style: FilledButton.styleFrom(
                                        backgroundColor: accent,
                                        foregroundColor: AppPalette.on(accent),
                                        shape: const RoundedRectangleBorder(
                                          borderRadius: AppRadius.radiusSm,
                                        ),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 6,
                                        ),
                                        minimumSize: const Size(0, 30),
                                      ),
                                      child: Text(
                                        item.actionLabel,
                                        style: const TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    )
                                  : MacosGlassPillButton(
                                      label: item.actionLabel,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 5,
                                      ),
                                      onPressed: () => openRecord(item.uuid),
                                    ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ],
          );
        },
      ),
    );
  }
}
