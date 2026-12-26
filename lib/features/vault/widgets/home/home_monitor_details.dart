part of '../../screens/vault_home_screen.dart';

// Vault home: the records of one password-health category.

extension _VaultHomeMonitorDetails on _VaultHomeScreenState {
  Widget _buildMonitorCategoryDetails({
    required BuildContext context,
    required _MonitorCategory category,
    required rust.PasswordHealth? health,
    required double maxW,
    required double hPad,
    required double topPad,
    required double bottomPad,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDesktopShell =
        (isDesktopUi) || MediaQuery.sizeOf(context).width >= 768;
    final isSplit =
        (isDesktopShell || maxW >= 720) &&
        category != _MonitorCategory.noTwoFactor;

    void openRecord(String uuid) {
      if (isSplit) {
        _setState(() => _selectedMonitorRecordUuid = uuid);
      } else {
        context.push('/vault/record/$uuid');
      }
    }

    final monitorQuery = _monitorSearchQuery.trim().toLowerCase();
    bool matchesText(List<String> fields) {
      if (monitorQuery.isEmpty) return true;
      for (final f in fields) {
        if (f.toLowerCase().contains(monitorQuery)) return true;
      }
      return false;
    }

    final leakedItems = _breachedRecords
        .where(
          (item) => matchesText([
            formatRecordTitle(item.title),
            item.title,
            item.username,
          ]),
        )
        .toList();

    final weakItems = (health?.weak ?? const <rust.PasswordHealthItem>[])
        .where(
          (item) => matchesText([
            formatRecordTitle(item.title),
            item.title,
            item.username,
            item.crackTime,
          ]),
        )
        .toList();

    final reusedGroups = <List<rust.PasswordHealthItem>>[
      if (health != null)
        for (final group in health.reused)
          if (group.items
                  .where(
                    (item) => matchesText([
                      formatRecordTitle(item.title),
                      item.title,
                      item.username,
                    ]),
                  )
                  .toList()
              case final matched when matched.isNotEmpty)
            matched,
    ];

    final staleItems = _staleLogins
        .where(
          (item) => matchesText([
            formatRecordTitle(item.title),
            item.title,
            item.username,
            item.primaryUri ?? '',
          ]),
        )
        .toList();

    final expiringItems = _expiring
        .where(
          (item) => matchesText([
            formatRecordTitle(item.title),
            item.title,
            _expiryKindLabel(item.kind),
            item.expiresOn,
          ]),
        )
        .toList();

    Widget buildListColumn({required bool singleColumn}) {
      return switch (category) {
        _MonitorCategory.leaked =>
          _breachedRecords.isEmpty
              ? _buildCategoryEmpty(
                  context,
                  _lastBreachScan == null
                      ? 'Run a breach scan to check your passwords privately.'
                      : 'No leaked passwords found.',
                )
              : leakedItems.isEmpty
              ? _buildCategoryEmpty(context, 'No matching items.')
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!isSplit)
                      _SectionTitle(
                        title: 'Leaked Passwords (${leakedItems.length})',
                        subtitle: 'Found in public data breaches (k-Anonymity)',
                        icon: Icons.gpp_bad_outlined,
                        tone: scheme.error,
                      ),
                    for (final item in leakedItems)
                      _MonitorRow(
                        icon: Icons.gpp_bad_outlined,
                        tone: scheme.error,
                        title: formatRecordTitle(item.title),
                        subtitle:
                            '${item.username.isNotEmpty ? "${item.username} · " : ""}seen in ${_formatBreachCount(item.breachCount)} breaches',
                        selected:
                            isSplit && _selectedMonitorRecordUuid == item.uuid,
                        onTap: () => openRecord(item.uuid),
                      ),
                  ],
                ),
        _MonitorCategory.weak =>
          health == null || health.weak.isEmpty
              ? _buildCategoryEmpty(context, 'No weak passwords found.')
              : weakItems.isEmpty
              ? _buildCategoryEmpty(context, 'No matching items.')
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!isSplit)
                      _SectionTitle(
                        title: 'Weak Passwords (${weakItems.length})',
                        subtitle: 'Guessable or easily crackable in minutes',
                        icon: Icons.warning_amber_rounded,
                        tone: scheme.error,
                      ),
                    if (singleColumn)
                      for (final item in weakItems)
                        _MonitorRow(
                          icon: Icons.gpp_bad_outlined,
                          tone: scheme.error,
                          title: formatRecordTitle(item.title),
                          subtitle:
                              '${item.username.isNotEmpty ? "${item.username} · " : ""}${item.crackTime.isNotEmpty ? item.crackTime : "Crackable in seconds"}',
                          subtitleColor: scheme.error,
                          selected: _selectedMonitorRecordUuid == item.uuid,
                          onTap: () => openRecord(item.uuid),
                        )
                    else
                      _ResponsiveMonitorCards(
                        children: [
                          for (final item in weakItems)
                            _MonitorRow(
                              margin: EdgeInsets.zero,
                              icon: Icons.gpp_bad_outlined,
                              tone: scheme.error,
                              title: formatRecordTitle(item.title),
                              subtitle:
                                  '${item.username.isNotEmpty ? "${item.username} · " : ""}${item.crackTime.isNotEmpty ? item.crackTime : "Crackable in seconds"}',
                              subtitleColor: scheme.error,
                              selected: _selectedMonitorRecordUuid == item.uuid,
                              onTap: () => openRecord(item.uuid),
                            ),
                        ],
                      ),
                  ],
                ),
        _MonitorCategory.reused =>
          health == null || health.reused.isEmpty
              ? _buildCategoryEmpty(context, 'No reused passwords found.')
              : reusedGroups.isEmpty
              ? _buildCategoryEmpty(context, 'No matching items.')
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!isSplit)
                      _SectionTitle(
                        title:
                            'Reused Passwords (${reusedGroups.fold<int>(0, (sum, g) => sum + g.length)} entries)',
                        subtitle: 'Accounts sharing the exact same password',
                        icon: Icons.copy_all_outlined,
                        tone: AppColors.attention,
                      ),
                    for (final groupItems in reusedGroups)
                      Card(
                        margin: const EdgeInsets.symmetric(vertical: 4),
                        shape: RoundedRectangleBorder(
                          borderRadius: AppRadius.radiusMd,
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  _ToneAvatar(
                                    icon: Icons.copy_all_outlined,
                                    tone: AppColors.attention,
                                    size: 36,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      'Shared by ${groupItems.length} accounts:',
                                      style: theme.textTheme.labelMedium
                                          ?.copyWith(
                                            color: AppColors.attention,
                                            fontWeight: FontWeight.w700,
                                          ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              const Divider(height: 1),
                              for (final item in groupItems)
                                ListTile(
                                  dense: true,
                                  selected:
                                      _selectedMonitorRecordUuid == item.uuid,
                                  selectedTileColor: scheme.primary.withValues(
                                    alpha: 0.10,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: AppRadius.radiusSm,
                                  ),
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                  ),
                                  leading: _ToneAvatar(
                                    icon: Icons.link_outlined,
                                    tone: AppColors.attention,
                                    size: 32,
                                  ),
                                  title: Text(
                                    formatRecordTitle(item.title),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  subtitle: item.username.isNotEmpty
                                      ? Text(
                                          item.username,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        )
                                      : null,
                                  trailing: Icon(
                                    Icons.chevron_right,
                                    size: 18,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                  onTap: () => openRecord(item.uuid),
                                ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
        _MonitorCategory.stale =>
          _staleLogins.isEmpty
              ? _buildCategoryEmpty(context, 'No stale passwords found.')
              : staleItems.isEmpty
              ? _buildCategoryEmpty(context, 'No matching items.')
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!isSplit)
                      _SectionTitle(
                        title: 'Long Time No Change (${staleItems.length})',
                        subtitle: 'Passwords unchanged for over 90 days',
                        icon: Icons.history_outlined,
                        tone: AppColors.warningStrong,
                      ),
                    if (singleColumn)
                      for (final item in staleItems)
                        _MonitorRow(
                          icon: Icons.history_outlined,
                          tone: AppColors.warningStrong,
                          title: formatRecordTitle(item.title),
                          subtitle: item.username.isNotEmpty
                              ? item.username
                              : 'Password not rotated recently',
                          selected: _selectedMonitorRecordUuid == item.uuid,
                          onTap: () => openRecord(item.uuid),
                        )
                    else
                      _ResponsiveMonitorCards(
                        children: [
                          for (final item in staleItems)
                            _MonitorRow(
                              margin: EdgeInsets.zero,
                              icon: Icons.history_outlined,
                              tone: AppColors.warningStrong,
                              title: formatRecordTitle(item.title),
                              subtitle: item.username.isNotEmpty
                                  ? item.username
                                  : 'Password not rotated recently',
                              selected: _selectedMonitorRecordUuid == item.uuid,
                              onTap: () => openRecord(item.uuid),
                            ),
                        ],
                      ),
                  ],
                ),
        _MonitorCategory.expiring =>
          _expiring.isEmpty
              ? _buildCategoryEmpty(context, 'No expiring cards or documents.')
              : expiringItems.isEmpty
              ? _buildCategoryEmpty(context, 'No matching items.')
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!isSplit)
                      _SectionTitle(
                        title: 'Expiring Soon (${expiringItems.length})',
                        subtitle: 'Cards and documents needing renewal',
                        icon: Icons.event_busy_outlined,
                        tone: AppColors.warningStrong,
                      ),
                    if (singleColumn)
                      for (final item in expiringItems)
                        _MonitorRow(
                          icon: switch (item.kind) {
                            'card' => Icons.credit_card,
                            'passport' => Icons.flight_outlined,
                            _ => Icons.directions_car_outlined,
                          },
                          tone: AppColors.warningStrong,
                          title: formatRecordTitle(item.title),
                          subtitle:
                              '${_expiryKindLabel(item.kind)} · '
                              '${item.daysLeft < 0 ? 'expired' : 'expires'} '
                              '${item.expiresOn}'
                              '${item.daysLeft < 0 ? '' : ' (${item.daysLeft} days)'}',
                          subtitleColor: AppColors.warningStrong,
                          subtitleWeight: FontWeight.w600,
                          selected: _selectedMonitorRecordUuid == item.uuid,
                          onTap: () => openRecord(item.uuid),
                        )
                    else
                      _ResponsiveMonitorCards(
                        children: [
                          for (final item in expiringItems)
                            _MonitorRow(
                              margin: EdgeInsets.zero,
                              icon: switch (item.kind) {
                                'card' => Icons.credit_card,
                                'passport' => Icons.flight_outlined,
                                _ => Icons.directions_car_outlined,
                              },
                              tone: AppColors.warningStrong,
                              title: formatRecordTitle(item.title),
                              subtitle:
                                  '${_expiryKindLabel(item.kind)} · '
                                  '${item.daysLeft < 0 ? 'expired' : 'expires'} '
                                  '${item.expiresOn}'
                                  '${item.daysLeft < 0 ? '' : ' (${item.daysLeft} days)'}',
                              subtitleColor: AppColors.warningStrong,
                              subtitleWeight: FontWeight.w600,
                              selected: _selectedMonitorRecordUuid == item.uuid,
                              onTap: () => openRecord(item.uuid),
                            ),
                        ],
                      ),
                  ],
                ),
        _MonitorCategory.noTwoFactor =>
          (health?.noTwoFactor ?? 0) == 0
              ? _buildCategoryEmpty(context, 'All logins have 2FA configured.')
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _SectionTitle(
                      title: 'Without 2FA (${health!.noTwoFactor})',
                      subtitle: 'Logins lacking time-based one-time password security',
                      icon: Icons.shield_outlined,
                      tone: scheme.onSurfaceVariant,
                    ),
                    Card(
                      margin: EdgeInsets.zero,
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Row(
                          children: [
                            _ToneAvatar(
                              icon: Icons.shield_outlined,
                              tone: scheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Text(
                                '${health.noTwoFactor} accounts rely purely on single-factor passwords. '
                                'Link an authenticator key to critical accounts to prevent account takeover.',
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
      };
    }

    if (isSplit) {
      final isDark = theme.brightness == Brightness.dark;
      final listWidth = maxW < 720 ? 250.0 : (maxW >= 1000 ? 340.0 : 280.0);
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: listWidth,
            child: ClipRect(
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                child: Container(
                  decoration: BoxDecoration(
                    color: isDark
                        ? AppPalette.surfaceDark.withValues(alpha: 0.65)
                        : AppPalette.canvasLight.withValues(alpha: 0.72),
                    border: Border(
                      right: BorderSide(
                        color: isDark
                            ? Colors.white.withValues(alpha: 0.08)
                            : Colors.black.withValues(alpha: 0.06),
                        width: 0.8,
                      ),
                    ),
                  ),
                  child: SingleChildScrollView(
                    padding: EdgeInsets.fromLTRB(12, 8, 12, bottomPad),
                    child: buildListColumn(singleColumn: true),
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 180),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              child: _selectedMonitorRecordUuid != null
                  ? RecordDetailScreen(
                      key: const ValueKey('desktop_monitor_detail'),
                      uuid: _selectedMonitorRecordUuid!,
                      embedded: true,
                      onClose: () =>
                          _setState(() => _selectedMonitorRecordUuid = null),
                    )
                  : KeyedSubtree(
                      key: const ValueKey('desktop_monitor_empty'),
                      child: _buildDesktopEmptyDetail(context, scheme),
                    ),
            ),
          ),
        ],
      );
    }

    // Mobile single-column monitor category lists: use a lazy ListView.builder
    // so vaults with hundreds of weak/reused/stale entries only build the rows
    // visible in the viewport (avoiding a 170+ ms open freeze & scroll jank).
    final mobilePadding = EdgeInsets.fromLTRB(hPad, topPad, hPad, bottomPad);
    switch (category) {
      case _MonitorCategory.leaked when leakedItems.isNotEmpty:
        return ListView.builder(
          padding: mobilePadding,
          itemCount: leakedItems.length + 1,
          itemBuilder: (context, i) {
            if (i == 0) {
              return _SectionTitle(
                title: 'Leaked Passwords (${leakedItems.length})',
                subtitle: 'Found in public data breaches (k-Anonymity)',
                icon: Icons.gpp_bad_outlined,
                tone: scheme.error,
              );
            }
            final item = leakedItems[i - 1];
            return KeyedSubtree(
              key: ValueKey(item.uuid),
              child: _MonitorRow(
                icon: Icons.gpp_bad_outlined,
                tone: scheme.error,
                title: formatRecordTitle(item.title),
                subtitle:
                    '${item.username.isNotEmpty ? "${item.username} · " : ""}seen in ${_formatBreachCount(item.breachCount)} breaches',
                selected: false,
                onTap: () => openRecord(item.uuid),
              ),
            );
          },
        );
      case _MonitorCategory.weak when health != null && health.weak.isNotEmpty:
        final items = health.weak;
        return ListView.builder(
          padding: mobilePadding,
          itemCount: items.length + 1,
          itemBuilder: (context, i) {
            if (i == 0) {
              return _SectionTitle(
                title: 'Weak Passwords (${items.length})',
                subtitle: 'Guessable or easily crackable in minutes',
                icon: Icons.warning_amber_rounded,
                tone: scheme.error,
              );
            }
            final item = items[i - 1];
            return KeyedSubtree(
              key: ValueKey(item.uuid),
              child: _MonitorRow(
                icon: Icons.gpp_bad_outlined,
                tone: scheme.error,
                title: formatRecordTitle(item.title),
                subtitle:
                    '${item.username.isNotEmpty ? "${item.username} · " : ""}${item.crackTime.isNotEmpty ? item.crackTime : "Crackable in seconds"}',
                subtitleColor: scheme.error,
                selected: _selectedMonitorRecordUuid == item.uuid,
                onTap: () => openRecord(item.uuid),
              ),
            );
          },
        );
      case _MonitorCategory.reused
          when health != null && health.reused.isNotEmpty:
        final groups = health.reused;
        return ListView.builder(
          padding: mobilePadding,
          itemCount: groups.length + 1,
          itemBuilder: (context, i) {
            if (i == 0) {
              return _SectionTitle(
                title: 'Reused Passwords (${health.reusedCount} entries)',
                subtitle: 'Accounts sharing the exact same password',
                icon: Icons.copy_all_outlined,
                tone: AppColors.attention,
              );
            }
            final group = groups[i - 1];
            return Card(
              margin: const EdgeInsets.symmetric(vertical: 4),
              clipBehavior: Clip.antiAlias,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        _ToneAvatar(
                          icon: Icons.copy_all_outlined,
                          tone: AppColors.attention,
                          size: 36,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Shared by ${group.items.length} accounts:',
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: AppColors.attention,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    const Divider(height: 1),
                    for (final item in group.items)
                      ListTile(
                        dense: true,
                        selected: _selectedMonitorRecordUuid == item.uuid,
                        selectedTileColor: scheme.primary.withValues(
                          alpha: 0.10,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: AppRadius.radiusSm,
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 6,
                        ),
                        leading: _ToneAvatar(
                          icon: Icons.link_outlined,
                          tone: AppColors.attention,
                          size: 32,
                        ),
                        title: Text(
                          formatRecordTitle(item.title),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: item.username.isNotEmpty
                            ? Text(
                                item.username,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              )
                            : null,
                        trailing: Icon(
                          Icons.chevron_right,
                          size: 18,
                          color: scheme.onSurfaceVariant,
                        ),
                        onTap: () => openRecord(item.uuid),
                      ),
                  ],
                ),
              ),
            );
          },
        );
      case _MonitorCategory.stale when _staleLogins.isNotEmpty:
        final items = _staleLogins;
        return ListView.builder(
          padding: mobilePadding,
          itemCount: items.length + 1,
          itemBuilder: (context, i) {
            if (i == 0) {
              return _SectionTitle(
                title: 'Long Time No Change (${items.length})',
                subtitle: 'Passwords unchanged for over 90 days',
                icon: Icons.history_outlined,
                tone: AppColors.warningStrong,
              );
            }
            final item = items[i - 1];
            return KeyedSubtree(
              key: ValueKey(item.uuid),
              child: _MonitorRow(
                icon: Icons.history_outlined,
                tone: AppColors.warningStrong,
                title: formatRecordTitle(item.title),
                subtitle: item.username.isNotEmpty
                    ? item.username
                    : 'Password not rotated recently',
                selected: _selectedMonitorRecordUuid == item.uuid,
                onTap: () => openRecord(item.uuid),
              ),
            );
          },
        );
      case _MonitorCategory.expiring when _expiring.isNotEmpty:
        final items = _expiring;
        return ListView.builder(
          padding: mobilePadding,
          itemCount: items.length + 1,
          itemBuilder: (context, i) {
            if (i == 0) {
              return _SectionTitle(
                title: 'Expiring Soon (${items.length})',
                subtitle: 'Cards and documents needing renewal',
                icon: Icons.event_busy_outlined,
                tone: AppColors.warningStrong,
              );
            }
            final item = items[i - 1];
            return KeyedSubtree(
              key: ValueKey(item.uuid),
              child: _MonitorRow(
                icon: switch (item.kind) {
                  'card' => Icons.credit_card,
                  'passport' => Icons.flight_outlined,
                  _ => Icons.directions_car_outlined,
                },
                tone: AppColors.warningStrong,
                title: formatRecordTitle(item.title),
                subtitle:
                    '${_expiryKindLabel(item.kind)} · '
                    '${item.daysLeft < 0 ? 'expired' : 'expires'} '
                    '${item.expiresOn}'
                    '${item.daysLeft < 0 ? '' : ' (${item.daysLeft} days)'}',
                subtitleColor: AppColors.warningStrong,
                subtitleWeight: FontWeight.w600,
                selected: _selectedMonitorRecordUuid == item.uuid,
                onTap: () => openRecord(item.uuid),
              ),
            );
          },
        );
      default:
        return SingleChildScrollView(
          padding: mobilePadding,
          child: buildListColumn(singleColumn: false),
        );
    }
  }
}
