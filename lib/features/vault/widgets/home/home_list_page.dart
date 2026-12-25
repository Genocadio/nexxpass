part of '../../screens/vault_home_screen.dart';

// Vault home: the record list page, its floating header and search.

extension _VaultHomeListPage on _VaultHomeScreenState {
  void _openList(String scope) {
    ref.read(recordTypeFilterProvider.notifier).state = scope == 'all'
        ? null
        : scope;
    _setState(() {
      _listScope = scope;
      _listSearchExpanded = false;
    });
  }

  void _closeList() {
    // Back to the dashboard with no card scope left behind: the next card
    // opens fresh, and nothing on the dashboard is filtered.
    ref.read(recordTypeFilterProvider.notifier).state = null;
    _searchController.clear();
    _setSearchQuery('', immediate: true);
    _searchFocusNode.unfocus();
    _setState(() {
      _listScope = null;
      _listSearchExpanded = false;
    });
  }

  /// Where the "add" button should land — a new record filed in the folder
  /// the user is standing in, or the default folder when browsing "All".
  String _newRecordLocation() {
    final folder = _currentFolder ?? defaultFolderUuid(_folders);
    return folder == null ? '/vault/new' : '/vault/new?folder=$folder';
  }

  // ── 1b. LIST PAGE ────────────────────────────────────────────────────────

  /// The page a dashboard card opens: floating header with back button,
  /// folder pill, and search icon floating above an infinite record list.
  Widget _buildListPage(String scope, ColorScheme scheme) {
    final query = ref.watch(searchQueryProvider);
    final allFiltered = ref.watch(filteredRecordsProvider);
    final records = _currentFolder == null
        ? allFiltered
        : allFiltered.where((r) => r.folderUuid == _currentFolder).toList();
    final topPadding = MediaQuery.of(context).padding.top;
    final headerOffset = topPadding + 64.0;

    return ValueListenableBuilder<List<SyncConflict>>(
      valueListenable: SyncConflictStore.instance.conflictsNotifier,
      builder: (context, conflicts, _) {
        final bannerOffset = conflicts.isNotEmpty ? 56.0 : 0.0;
        return Stack(
          children: [
            // 1. Records list scrolling continuously underneath the floating header
            Positioned.fill(
              child: records.isEmpty
                  ? LayoutBuilder(
                      builder: (context, constraints) => SingleChildScrollView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: EdgeInsets.only(
                          top: headerOffset + bannerOffset,
                          bottom: 96,
                        ),
                        child: SizedBox(
                          height: constraints.maxHeight > headerOffset
                              ? constraints.maxHeight - headerOffset
                              : constraints.maxHeight,
                          child: _loading || !_foldersLoaded
                              ? const Center(child: RoundedSpinner())
                              : _EmptyState(
                                  isFiltered:
                                      query.trim().isNotEmpty || scope != 'all',
                                  needsFolder: _folders.isEmpty,
                                  onAdd: () =>
                                      context.push(_newRecordLocation()),
                                  onCreateFolder: _createFolderFromHome,
                                ),
                        ),
                      ),
                    )
                  : ListView.builder(
                      padding: EdgeInsets.only(
                        top: headerOffset + bannerOffset,
                        bottom: 96,
                      ),
                      itemCount: records.length,
                      itemBuilder: (context, i) {
                        final rec = records[i];
                        return KeyedSubtree(
                          key: ValueKey(rec.uuid),
                          child: _VaultRecordCard(
                            record: rec,
                            scheme: scheme,
                            onTap: () =>
                                context.push('/vault/record/${rec.uuid}'),
                          ),
                        );
                      },
                    ),
            ),

            // 2. Floating header anchored at top
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: _buildFloatingListHeader(scope, scheme),
                ),
              ),
            ),

            // 3. Sync conflict banner just below the floating header
            Positioned(
              top: headerOffset,
              left: 0,
              right: 0,
              child: const SyncConflictBanner(),
            ),
          ],
        );
      },
    );
  }

  Widget _buildFloatingListHeader(String scope, ColorScheme scheme) {
    final isExpanded = _listSearchExpanded || _searchController.text.isNotEmpty;

    return Row(
      children: [
        _buildFloatingGlassIconButton(
          icon: Icons.arrow_back_rounded,
          tooltip: isExpanded ? 'Close search' : 'Back to dashboard',
          onTap: () {
            if (isExpanded) {
              _searchController.clear();
              _setSearchQuery('', immediate: true);
              _searchFocusNode.unfocus();
              _setState(() => _listSearchExpanded = false);
            } else {
              _closeList();
            }
          },
          scheme: scheme,
        ),
        const SizedBox(width: 8),
        if (!isExpanded) ...[
          Expanded(
            child: Center(child: _buildActiveFolderPill(scheme, compact: true)),
          ),
          const SizedBox(width: 8),
        ],
        if (isExpanded)
          Expanded(child: _buildSearchPill(scheme, isExpanded: true))
        else
          _buildSearchPill(scheme, isExpanded: false),
      ],
    );
  }

  Widget _buildSearchPill(ColorScheme scheme, {required bool isExpanded}) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final skipBlur = !kIsWeb && Platform.isAndroid;
    if (!isExpanded) {
      final pill = Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: isDark
              ? AppPalette.surfaceDark.withValues(alpha: skipBlur ? 0.94 : 0.82)
              : Colors.white.withValues(alpha: skipBlur ? 0.96 : 0.90),
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(
            color: isDark
                ? Colors.white.withValues(alpha: 0.16)
                : Colors.black.withValues(alpha: 0.10),
            width: 1.2,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.08),
              blurRadius: 14,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Stack(
          alignment: Alignment.center,
          children: [
            SizedBox(
              width: 44,
              height: 44,
              child: Opacity(
                opacity: 0.0,
                child: TextField(
                  controller: _searchController,
                  focusNode: _searchFocusNode,
                  onChanged: (q) {
                    noteUserInteraction?.call();
                    _setSearchQuery(q);
                    if (q.isNotEmpty && !_listSearchExpanded) {
                      _setState(() => _listSearchExpanded = true);
                    }
                  },
                ),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.search_rounded, size: 20),
              color: isDark ? Colors.white : AppColors.mainBlack,
              tooltip: 'Search',
              padding: EdgeInsets.zero,
              onPressed: () {
                _setState(() => _listSearchExpanded = true);
                _searchFocusNode.requestFocus();
              },
            ),
          ],
        ),
      );
      return ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: skipBlur
            ? pill
            : BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                child: pill,
              ),
      );
    }
    return _buildSearchField(scheme);
  }

  Widget _buildFloatingGlassIconButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    required ColorScheme scheme,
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
          color: isDark
              ? Colors.white.withValues(alpha: 0.16)
              : Colors.black.withValues(alpha: 0.10),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.08),
            blurRadius: 14,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: IconButton(
          icon: Icon(icon, size: 20),
          color: isDark ? Colors.white : AppColors.mainBlack,
          tooltip: tooltip,
          padding: EdgeInsets.zero,
          onPressed: onTap,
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

  Widget _buildSearchField(ColorScheme scheme) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final skipBlur = !kIsWeb && Platform.isAndroid;
    final field = Container(
      height: 44,
      decoration: BoxDecoration(
        color: isDark
            ? AppPalette.surfaceDark.withValues(alpha: skipBlur ? 0.94 : 0.82)
            : Colors.white.withValues(alpha: skipBlur ? 0.96 : 0.90),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.16)
              : Colors.black.withValues(alpha: 0.10),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.08),
            blurRadius: 14,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: TextField(
        controller: _searchController,
        focusNode: _searchFocusNode,
        textAlignVertical: TextAlignVertical.center,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w500,
          color: isDark ? Colors.white : AppColors.mainBlack,
        ),
        // Typing is activity: keystrokes arrive from the IME's own window and
        // never reach the root pointer listener that arms auto-lock.
        onChanged: (q) {
          noteUserInteraction?.call();
          _setSearchQuery(q);
          if (_listScope != null && q.isNotEmpty && !_listSearchExpanded) {
            _setState(() => _listSearchExpanded = true);
          }
        },
        decoration: InputDecoration(
          isDense: true,
          filled: false,
          fillColor: Colors.transparent,
          hintText: 'Search vault…',
          hintStyle: TextStyle(
            fontSize: 14,
            color: isDark
                ? Colors.white.withValues(alpha: 0.50)
                : Colors.black.withValues(alpha: 0.45),
          ),
          prefixIcon: Icon(
            Icons.search_rounded,
            size: 20,
            color: isDark ? Colors.white70 : Colors.black87,
          ),
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 8,
            vertical: 10,
          ),
          suffixIcon: _searchController.text.isNotEmpty
              ? IconButton(
                  icon: const Icon(Icons.clear_rounded, size: 18),
                  color: isDark ? Colors.white70 : Colors.black87,
                  padding: EdgeInsets.zero,
                  onPressed: () {
                    _searchController.clear();
                    _setSearchQuery('', immediate: true);
                  },
                )
              : null,
        ),
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: skipBlur
          ? field
          : BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
              child: field,
            ),
    );
  }
}
