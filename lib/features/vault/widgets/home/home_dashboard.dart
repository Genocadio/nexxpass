part of '../../screens/vault_home_screen.dart';

// Vault home: the dashboard, its header, search results and scope cards.

extension _VaultHomeDashboard on _VaultHomeScreenState {
  void _closeDashboardSearch() {
    _searchController.clear();
    _setSearchQuery('', immediate: true);
    _searchFocusNode.unfocus();
    _setState(() => _dashboardSearchExpanded = false);
  }

  Widget _buildDashboard(ColorScheme scheme) {
    final hasItems = ref.watch(recordsProvider).isNotEmpty;
    final query = ref.watch(searchQueryProvider);

    return ListenableBuilder(
      listenable: Listenable.merge([
        SyncConflictStore.instance.conflictsNotifier,
        SyncEngine.instance.stateNotifier,
        SyncEngine.instance.lastErrorNotifier,
      ]),
      builder: (context, _) {
        final conflicts = SyncConflictStore.instance.conflictsNotifier.value;
        final syncState = SyncEngine.instance.stateNotifier.value;
        final syncError = SyncEngine.instance.lastErrorNotifier.value;
        final notices = _collectHomeNotices(conflicts, syncState, syncError);
        _syncNoticeToastState(notices);

        final isSearchExpanded =
            _dashboardSearchExpanded || _searchController.text.isNotEmpty;
        final showSearchResults =
            isSearchExpanded && query.trim().isNotEmpty && hasItems;

        return Column(
          children: [
            SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: _buildDashboardTopHeader(
                  scheme,
                  hasItems: hasItems,
                  isSearchExpanded: isSearchExpanded,
                  notices: notices,
                ),
              ),
            ),
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(
                    child: showSearchResults
                        ? _buildDashboardSearchResults(scheme, query)
                        : _buildDashboardContent(scheme),
                  ),
                  if (notices.isNotEmpty &&
                      _noticeCardVisible &&
                      !isSearchExpanded)
                    Positioned(
                      top: 4,
                      left: 16,
                      right: 16,
                      child: _buildFloatingNoticeCard(scheme, notices),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildDashboardTopHeader(
    ColorScheme scheme, {
    required bool hasItems,
    required bool isSearchExpanded,
    required List<_HomeNotice> notices,
  }) {
    final hasNotices = notices.isNotEmpty;
    final dotColor = notices.any((n) => n.color == scheme.error)
        ? scheme.error
        : AppColors.warningStrong;

    return SizedBox(
      height: 44,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 220),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (child, animation) =>
            FadeTransition(opacity: animation, child: child),
        child: isSearchExpanded
            ? Row(
                key: const ValueKey('dashboard-search-expanded'),
                children: [
                  _buildFloatingGlassIconButton(
                    icon: Icons.arrow_back_rounded,
                    tooltip: 'Close search',
                    onTap: _closeDashboardSearch,
                    scheme: scheme,
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: _buildSearchField(scheme)),
                ],
              )
            : Row(
                key: const ValueKey('dashboard-header-collapsed'),
                children: [
                  if (hasNotices)
                    _buildNotificationPillButton(
                      scheme: scheme,
                      dotColor: dotColor,
                      isOpen: _noticeCardVisible,
                      onTap: () {
                        if (_noticeCardVisible) {
                          _hideFloatingNoticeCard();
                        } else {
                          _showFloatingNoticeCard(autoCollapse: false);
                        }
                      },
                    )
                  else if (hasItems)
                    const SizedBox(width: 44),
                  if (hasNotices || hasItems) const SizedBox(width: 8),
                  Expanded(
                    child: Center(
                      child: _buildActiveFolderPill(scheme, compact: true),
                    ),
                  ),
                  if (hasNotices || hasItems) const SizedBox(width: 8),
                  if (hasItems)
                    _buildFloatingGlassIconButton(
                      icon: Icons.search_rounded,
                      tooltip: 'Search',
                      onTap: () {
                        _hideFloatingNoticeCard();
                        _setState(() => _dashboardSearchExpanded = true);
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (mounted) _searchFocusNode.requestFocus();
                        });
                      },
                      scheme: scheme,
                    )
                  else if (hasNotices)
                    const SizedBox(width: 44),
                ],
              ),
      ),
    );
  }

  Widget _buildDashboardSearchResults(ColorScheme scheme, String query) {
    final allFiltered = ref.watch(filteredRecordsProvider);
    final records = _currentFolder == null
        ? allFiltered
        : allFiltered.where((r) => r.folderUuid == _currentFolder).toList();
    if (records.isEmpty) {
      return Center(
        child: _EmptyState(
          isFiltered: true,
          needsFolder: _folders.isEmpty,
          onAdd: () => context.push(_newRecordLocation()),
          onCreateFolder: _createFolderFromHome,
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.only(top: 4, bottom: 96),
      itemCount: records.length,
      itemBuilder: (context, i) {
        final rec = records[i];
        return KeyedSubtree(
          key: ValueKey(rec.uuid),
          child: _VaultRecordCard(
            record: rec,
            scheme: scheme,
            onTap: () => context.push('/vault/record/${rec.uuid}'),
          ),
        );
      },
    );
  }

  Widget _buildDashboardContent(ColorScheme scheme) {
    final all = ref.watch(recordsProvider);

    // An empty vault still shows the shape of what will live here: a few
    // zero-count cards, then the one action that fills them. If there is
    // nothing live but the trash holds items, its door stays.
    if (all.isEmpty) {
      final noFolders = _folders.isEmpty;
      final cards = <Widget>[
        for (final scope in const ['all', 'login', 'card'])
          _scopeCard(scope, 0, scheme),
        if (_trashCount > 0) _trashCard(scheme),
      ];
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
        children: [
          LayoutBuilder(
            builder: (context, constraints) => GridView(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: switch (constraints.maxWidth) {
                  < 340 => 2,
                  >= 560 => 4,
                  _ => 3,
                },
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
                childAspectRatio: switch (constraints.maxWidth) {
                  < 340 => 1.05,
                  >= 560 => 1.0,
                  _ => 0.92,
                },
              ),
              children: cards,
            ),
          ),
          const SizedBox(height: 32),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  noFolders
                      ? Icons.create_new_folder_outlined
                      : Icons.key_outlined,
                  size: 56,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: noFolders
                      ? _createFolderFromHome
                      : () => context.push(_newRecordLocation()),
                  icon: const Icon(Icons.add),
                  label: Text(noFolders ? 'Add folder' : 'Add your first item'),
                ),
              ],
            ),
          ),
        ],
      );
    }

    // Type cards count the folder being browsed; scopes holding nothing are
    // hidden rather than shown as zeroes. Trash keeps its door.
    final (scopeCounts, edited) = _dashboardStatsFor(all, _currentFolder);
    final strip = _recentlyUsed(all, _currentFolder, fallback: edited);
    final cards = <Widget>[
      for (final scope in _dashboardScopes)
        if ((scopeCounts[scope] ?? 0) case final count when count > 0)
          _scopeCard(scope, count, scheme),
      if (_trashCount > 0) _trashCard(scheme),
    ];

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
      children: [
        if (strip.isNotEmpty) ...[
          Text(
            'Recent',
            style: Theme.of(context).textTheme.titleSmall
                ?.copyWith(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 96,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (final record in strip) ...[
                  _RecentCard(record: record, scheme: scheme),
                  const SizedBox(width: 8),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (_currentFolder != null && (scopeCounts['all'] ?? 0) == 0)
          Padding(
            padding: const EdgeInsets.only(top: 24, bottom: 8),
            child: Text(
              'This folder is empty',
              style: Theme.of(context).textTheme.bodyMedium
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        if (cards.isNotEmpty)
          LayoutBuilder(
            builder: (context, constraints) => GridView(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                // Wide screens get more columns so the tiles stay card-sized
                // instead of ballooning; narrow phones drop to two so the
                // labels fit without ellipsing.
                crossAxisCount: switch (constraints.maxWidth) {
                  < 340 => 2,
                  >= 560 => 4,
                  _ => 3,
                },
                childAspectRatio: switch (constraints.maxWidth) {
                  < 340 => 1.05,
                  >= 560 => 1.0,
                  _ => 0.94,
                },
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
              ),
              children: cards,
            ),
          ),
      ],
    );
  }

  Widget _scopeCard(String scope, int count, ColorScheme scheme) {
    final meta = _scopeMeta(scope, scheme);
    return _TypeCountCard(
      label: meta.$1,
      count: count,
      icon: meta.$2,
      tone: meta.$3,
      onTap: () => _openList(scope),
    );
  }

  Widget _trashCard(ColorScheme scheme) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final skipBlur = !kIsWeb && Platform.isAndroid;
    final content = Container(
      decoration: BoxDecoration(
        color: isDark
            ? AppPalette.surfaceDark.withValues(alpha: skipBlur ? 0.94 : 0.82)
            : Colors.white.withValues(alpha: skipBlur ? 0.96 : 0.90),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: isDark
              ? scheme.error.withValues(alpha: 0.38)
              : scheme.error.withValues(alpha: 0.28),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.38 : 0.07),
            blurRadius: 18,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.lg),
          onTap: () async {
            // On desktop the trash opens beside the sidebar, like any section.
            if (_isDesktopLayout) {
              _setState(() => _currentTab = _HomeTab.trash);
              return;
            }
            await context.push('/trash');
            if (mounted) {
              await _refreshList();
              await _loadTrashCount();
            }
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.center,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: scheme.error.withValues(
                        alpha: isDark ? 0.20 : 0.12,
                      ),
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      border: Border.all(
                        color: scheme.error.withValues(
                          alpha: isDark ? 0.30 : 0.18,
                        ),
                        width: 1,
                      ),
                    ),
                    child: Icon(
                      Icons.delete_outline,
                      color: scheme.error,
                      size: 18,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '$_trashCount',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.5,
                      color: scheme.error,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Trash',
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.2,
                      color: scheme.error.withValues(alpha: 0.85),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    return Card(
      elevation: 0,
      color: Colors.transparent,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      clipBehavior: Clip.antiAlias,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: skipBlur
            ? content
            : BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
                child: content,
              ),
      ),
    );
  }
}
