part of '../../screens/vault_home_screen.dart';

// Vault home: the desktop list and detail panes and record tiles.

extension _VaultHomeDesktopPanes on _VaultHomeScreenState {
  Widget _buildDesktopVaultPanes(BuildContext context, ColorScheme scheme) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final allFiltered = ref.watch(filteredRecordsProvider);
    final records = _currentFolder == null
        ? allFiltered
        : allFiltered.where((r) => r.folderUuid == _currentFolder).toList();

    final listPane = MacosFloatingPane(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Top [Search pill] [✨ Generator] [+ New] toolbar matching Vault.png
          Stack(
            children: [
              const Positioned.fill(
                child: DesktopWindowDragRegion(child: SizedBox.expand()),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: MacosSearchPill(
                        controller: _searchController,
                        focusNode: _searchFocusNode,
                        hintText: 'Search',
                        onChanged: (v) {
                          ref.read(searchQueryProvider.notifier).state = v;
                          _setState(() {});
                        },
                        onClear: () {
                          _searchController.clear();
                          ref.read(searchQueryProvider.notifier).state = '';
                          _setState(() {});
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Tooltip(
                      message: 'Generate password',
                      child: InkWell(
                        onTap: _showFloatingGeneratorDialog,
                        borderRadius: BorderRadius.circular(AppRadius.sm),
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
                            Icons.auto_awesome_outlined,
                            size: 17,
                            color: theme.colorScheme.onSurface,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Tooltip(
                      message: 'New item',
                      child: InkWell(
                        onTap: () => _showUiRefNewItemPopover(context),
                        borderRadius: BorderRadius.circular(AppRadius.sm),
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
                            Icons.add_rounded,
                            size: 19,
                            color: theme.colorScheme.onSurface,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          Expanded(
            child: records.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24.0),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            CupertinoIcons.tray,
                            size: 38,
                            color: scheme.onSurfaceVariant.withValues(
                              alpha: 0.4,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            _searchController.text.isNotEmpty
                                ? 'No matching records'
                                : 'No items here',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            _searchController.text.isNotEmpty
                                ? 'Try a different search term.'
                                : 'Click + to add an item.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant.withValues(
                                alpha: 0.7,
                              ),
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    ),
                  )
                : Builder(
                    builder: (context) {
                      // All Items opens on what was used last; the full list
                      // follows. Scopes, folders and searches show just
                      // their matches.
                      final showRecent =
                          _desktopScope == 'all' &&
                          _currentFolder == null &&
                          _searchController.text.isEmpty;
                      final recent = showRecent
                          ? _recentlyUsed(records, null, limit: 3)
                          : const <rust.RecordListItem>[];
                      Widget header(String text) => Padding(
                        padding: const EdgeInsets.fromLTRB(10, 10, 10, 4),
                        child: Text(
                          text,
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      );
                      // Built lazily: only the rows on screen are made.
                      final lead = <Widget>[
                        if (recent.isNotEmpty) ...[
                          header('Recent'),
                          for (final rec in recent)
                            _buildDesktopRecordTile(
                              record: rec,
                              scheme: scheme,
                              isSelected: false,
                            ),
                          header('All items'),
                        ],
                      ];
                      return ListView.separated(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        itemCount: lead.length + records.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 2),
                        itemBuilder: (context, i) {
                          if (i < lead.length) return lead[i];
                          final rec = records[i - lead.length];
                          return _buildDesktopRecordTile(
                            record: rec,
                            scheme: scheme,
                            isSelected: _selectedRecordUuid == rec.uuid,
                          );
                        },
                      );
                    },
                  ),
          ),
        ],
      ),
    );

    Widget buildDetailPane({required bool showBackButton}) {
      return MacosFloatingPane(
        child: Column(
          children: [
            if (showBackButton)
              Stack(
                children: [
                  const Positioned.fill(
                    child: DesktopWindowDragRegion(child: SizedBox.expand()),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                    child: Row(
                      children: [
                        Material(
                          color: Colors.transparent,
                          child: InkWell(
                            onTap: () => _setState(() {
                              _selectedRecordUuid = null;
                              _desktopEditorKind = null;
                              _desktopEditingUuid = null;
                            }),
                            borderRadius: BorderRadius.circular(AppRadius.sm),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 34,
                                  height: 34,
                                  decoration: BoxDecoration(
                                    borderRadius: AppRadius.radiusSm,
                                    color: MacosUiTokens.pillFill(isDark),
                                    border: Border.all(
                                      color: MacosUiTokens.paneBorder(isDark),
                                    ),
                                  ),
                                  child: Icon(
                                    CupertinoIcons.chevron_left,
                                    size: 16,
                                    color: scheme.onSurface,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Text(
                                  'Items',
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                    color: scheme.onSurface,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              )
            else
              const DesktopWindowDragRegion(child: SizedBox(height: 12)),
            Expanded(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                child: _isDesktopEditorActive
                    ? RecordEditScreen(
                        key: ValueKey(
                          'desktop_editor_${_desktopEditingUuid ?? _desktopEditorKind}',
                        ),
                        uuid: _desktopEditingUuid,
                        initialKind: _desktopEditorKind,
                        initialFolderUuid: _currentFolder,
                        embedded: true,
                        onSaved: (savedUuid) {
                          _setState(() {
                            if (savedUuid != null) {
                              _selectedRecordUuid = savedUuid;
                            }
                            _desktopEditorKind = null;
                            _desktopEditingUuid = null;
                          });
                          _loadMonitorData(ref.read(recordsProvider));
                        },
                        onCancelled: () => _setState(() {
                          _desktopEditorKind = null;
                          _desktopEditingUuid = null;
                        }),
                      )
                    : _selectedRecordUuid != null
                    ? RecordDetailScreen(
                        key: ValueKey(
                          'desktop_vault_detail_$_selectedRecordUuid',
                        ),
                        uuid: _selectedRecordUuid!,
                        embedded: true,
                        onClose: () =>
                            _setState(() => _selectedRecordUuid = null),
                        onEdit: () => _setState(() {
                          _desktopEditorKind = null;
                          _desktopEditingUuid = _selectedRecordUuid;
                        }),
                      )
                    : KeyedSubtree(
                        key: const ValueKey('desktop_vault_empty'),
                        child: _buildDesktopEmptyDetail(context, scheme),
                      ),
              ),
            ),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final compactView =
            _isCompactDesktopSidebar(context) || constraints.maxWidth < 740;
        if (compactView) {
          return (_selectedRecordUuid != null || _isDesktopEditorActive)
              ? buildDetailPane(showBackButton: true)
              : listPane;
        }
        final listWidth = (constraints.maxWidth * 0.36).clamp(230.0, 300.0);
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(width: listWidth, child: listPane),
            const SizedBox(width: MacosUiTokens.windowInset),
            Expanded(child: buildDetailPane(showBackButton: false)),
          ],
        );
      },
    );
  }

  Widget _buildDesktopRecordTile({
    required rust.RecordListItem record,
    required ColorScheme scheme,
    required bool isSelected,
  }) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final isCard = record.recordType == 'card';
    final subtitle = isCard
        ? (record.cardBrand ?? 'Payment card')
        : record.username.trim().isNotEmpty
        ? record.username
        : _recordTypeLabel(record.recordType);

    final icon = switch (record.recordType) {
      'card' => CupertinoIcons.creditcard,
      'identity' => CupertinoIcons.person_crop_rectangle,
      'authenticator' => CupertinoIcons.timer,
      'secure_note' => CupertinoIcons.doc_text,
      'ssh_key' => CupertinoIcons.chevron_left_slash_chevron_right,
      'wifi' => CupertinoIcons.wifi,
      'database' => CupertinoIcons.cube_box,
      'api_credential' => CupertinoIcons.slider_horizontal_3,
      'environment' => CupertinoIcons.square_stack_3d_up,
      'passkey' => CupertinoIcons.person_badge_plus,
      _ => CupertinoIcons.person_crop_circle,
    };

    final tone = AppColors.forRecordType(record.recordType, scheme);

    final warning = _recordWarnings[record.uuid];
    final accent = MacosUiTokens.accentOf(context);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      margin: EdgeInsets.zero,
      decoration: BoxDecoration(
        color: isSelected
            ? MacosUiTokens.selectedPillFillOf(context)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.md),
          hoverColor: MacosUiTokens.pillFill(isDark),
          onTap: () {
            _setState(() {
              _selectedRecordUuid = record.uuid;
              _desktopEditorKind = null;
              _desktopEditingUuid = null;
            });
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            child: Row(
              children: [
                if (record.recordType != 'login')
                  CircleAvatar(
                    radius: 17,
                    backgroundColor: tone.withValues(alpha: 0.14),
                    child: Icon(icon, color: tone, size: 17),
                  )
                else
                  VaultFavicon(
                    url: record.primaryUri,
                    title: record.title,
                    size: 34,
                  ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        formatRecordTitle(
                          record.title,
                          fallback: _recordTypeLabel(record.recordType),
                        ),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: isSelected
                              ? FontWeight.w600
                              : FontWeight.w500,
                          fontSize: 13.5,
                          color: isSelected
                              ? accent
                              : theme.colorScheme.onSurface,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: 11.5,
                          color: scheme.onSurfaceVariant.withValues(
                            alpha: 0.75,
                          ),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (hasTwoFactor(record)) ...[
                        const SizedBox(height: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: isDark
                                ? Colors.white.withValues(alpha: 0.06)
                                : Colors.black.withValues(alpha: 0.04),
                            borderRadius: BorderRadius.circular(AppRadius.sm),
                            border: Border.all(
                              color: isDark
                                  ? Colors.white.withValues(alpha: 0.10)
                                  : Colors.black.withValues(alpha: 0.06),
                              width: 0.8,
                            ),
                          ),
                          child: TotpListCode(uuid: record.uuid, height: 22),
                        ),
                      ],
                    ],
                  ),
                ),
                if (warning != null ||
                    hasPasskey(record) ||
                    isCard ||
                    record.favorite ||
                    isInsecureRecordUri(
                      primaryUri: record.primaryUri,
                      url: record.primaryUri,
                      title: record.title,
                    )) ...[
                  const SizedBox(width: 6),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (warning != null)
                        Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: Tooltip(
                            message: warning.tooltip,
                            waitDuration: const Duration(milliseconds: 200),
                            child: Icon(
                              warning.icon,
                              size: 14,
                              color: warning.color(isDark),
                            ),
                          ),
                        ),
                      if (isInsecureRecordUri(
                        primaryUri: record.primaryUri,
                        url: record.primaryUri,
                        title: record.title,
                      ))
                        const Padding(
                          padding: EdgeInsets.only(right: 4),
                          child: Tooltip(
                            message: 'Insecure HTTP link',
                            child: Icon(
                              Icons.lock_open_rounded,
                              size: 14,
                              color: AppColors.warningStrong,
                            ),
                          ),
                        ),
                      if (hasPasskey(record))
                        const Padding(
                          padding: EdgeInsets.only(right: 4),
                          child: Tooltip(
                            message: 'Passkey',
                            child: Icon(
                              Icons.vpn_key_outlined,
                              size: 15,
                              color: AppColors.passkey,
                            ),
                          ),
                        ),
                      if (isCard)
                        Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: Tooltip(
                            message: 'Payment Card',
                            child: Icon(
                              Icons.credit_card_outlined,
                              size: 15,
                              color: scheme.secondary,
                            ),
                          ),
                        ),
                      if (record.favorite)
                        const Icon(
                          CupertinoIcons.star_fill,
                          size: 14,
                          color: AppColors.favorite,
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
