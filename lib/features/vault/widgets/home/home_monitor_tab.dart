part of '../../screens/vault_home_screen.dart';

// Vault home: the password-health tab, its header and empty states.

extension _VaultHomeMonitorTab on _VaultHomeScreenState {
  Widget _buildMonitorTab() {
    final health = _passwordHealth;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    // The monitor audits live records only; with nothing in the vault
    // there is no score to invent — say so instead of showing a fake 100.
    final hasRecords = ref.watch(recordsProvider).isNotEmpty;

    final score = _computeHealthScore(
      health,
      _staleLogins.length,
      _expiring.length,
    );
    final scoreLabel = score >= 85
        ? 'Excellent Security'
        : score >= 65
        ? 'Good Protection'
        : score >= 45
        ? 'Needs Attention'
        : 'Vulnerable Vault';

    final scoreColor = score >= 85
        ? AppColors.success
        : score >= 65
        ? AppColors.good
        : score >= 45
        ? AppColors.warningStrong
        : scheme.error;

    final totalIssues = _uniqueFlaggedUuids(health).length;

    final isDesktopShell =
        (isDesktopUi) || MediaQuery.sizeOf(context).width >= 768;

    if (isMacOSUi) {
      return _buildMacosUiRefMonitorTab(
        context: context,
        health: health,
        hasRecords: hasRecords,
        score: score,
        scoreLabel: scoreLabel,
        scoreColor: scoreColor,
        totalIssues: totalIssues,
      );
    }

    final topOffset = isDesktopShell ? 12.0 : floatingHeaderTopOffset(context);

    return PopScope(
      canPop: _monitorCategory == null && !_monitorSearchExpanded,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          if (_monitorSearchExpanded || _monitorSearchQuery.isNotEmpty) {
            _clearMonitorSearch();
          } else if (_monitorCategory != null) {
            _setState(() {
              _monitorCategory = null;
              _selectedMonitorRecordUuid = null;
            });
          }
        }
      },
      child: Stack(
        children: [
          Positioned.fill(
            child: !hasRecords
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 32),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.health_and_safety_outlined,
                            size: 56,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(height: 16),
                          Text(
                            'Nothing to monitor yet',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Add logins to your vault and the monitor will '
                            'score password health, flag weak and reused '
                            'credentials, and track expiring items.',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                : _loadingMonitor && health == null
                ? const Center(child: RoundedSpinner())
                : LayoutBuilder(
                    builder: (context, constraints) {
                      final maxW = constraints.maxWidth;
                      final isWide = maxW >= 900;
                      final isTablet = maxW >= 600;
                      final hPad = isTablet ? 24.0 : 16.0;
                      final bottomPad = isWide ? 32.0 : 96.0;

                      if (_monitorCategory != null) {
                        return _buildMonitorCategoryDetails(
                          context: context,
                          category: _monitorCategory!,
                          health: health,
                          maxW: maxW,
                          hPad: hPad,
                          topPad: topOffset,
                          bottomPad: bottomPad,
                        );
                      }

                      final strongCount =
                          (health != null && health.scoreCounts.length >= 5)
                          ? (health.scoreCounts[3] + health.scoreCounts[4])
                          : 0;

                      final heroCard = Card(
                        elevation: 0,
                        margin: EdgeInsets.zero,
                        shape: RoundedRectangleBorder(
                          borderRadius: AppRadius.radiusLg,
                          side: BorderSide(
                            color: scoreColor.withValues(alpha: 0.25),
                            width: 1.2,
                          ),
                        ),
                        child: Container(
                          decoration: BoxDecoration(
                            borderRadius: AppRadius.radiusLg,
                            gradient: LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [
                                scoreColor.withValues(alpha: 0.08),
                                scheme.surface.withValues(alpha: 0.0),
                              ],
                            ),
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 24,
                            vertical: 22,
                          ),
                          child: Row(
                            children: [
                              Stack(
                                alignment: Alignment.center,
                                children: [
                                  SizedBox(
                                    width: 92,
                                    height: 92,
                                    child: RoundedSpinner(
                                      value: (score / 100.0).clamp(0.0, 1.0),
                                      strokeWidth: 9,
                                      strokeCap: StrokeCap.round,
                                      backgroundColor:
                                          scheme.surfaceContainerHighest,
                                      valueColor: AlwaysStoppedAnimation<Color>(
                                        scoreColor,
                                      ),
                                    ),
                                  ),
                                  Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        '$score',
                                        style: theme.textTheme.headlineMedium
                                            ?.copyWith(
                                              fontWeight: FontWeight.w800,
                                              color: scoreColor,
                                              height: 1.0,
                                            ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '/ 100',
                                        style: theme.textTheme.labelSmall
                                            ?.copyWith(
                                              color: scheme.onSurfaceVariant,
                                            ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                              const SizedBox(width: 24),
                              Expanded(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 4,
                                      ),
                                      decoration: BoxDecoration(
                                        color: scoreColor.withValues(
                                          alpha: 0.14,
                                        ),
                                        borderRadius: BorderRadius.circular(
                                          AppRadius.lg,
                                        ),
                                      ),
                                      child: Text(
                                        scoreLabel,
                                        style: theme.textTheme.labelMedium
                                            ?.copyWith(
                                              fontWeight: FontWeight.w700,
                                              color: scoreColor,
                                            ),
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      health == null || health.total == 0
                                          ? 'Add logins to your vault to monitor password health and weak credentials.'
                                          : '${health.total} accounts monitored · '
                                                '${totalIssues == 0 ? "All clear, no risks detected." : "$totalIssues items need attention."}',
                                      style: theme.textTheme.bodyMedium
                                          ?.copyWith(
                                            color: scheme.onSurfaceVariant,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      );

                      final metricGrid = _MonitorGrid(
                        leakedCount: _breachedRecords.length,
                        weakCount: health?.weak.length ?? 0,
                        reusedCount: health?.reusedCount ?? 0,
                        staleCount: _staleLogins.length,
                        expiringCardsCount: _expiring.length,
                        noTwoFactorCount: health?.noTwoFactor ?? 0,
                        strongCount: strongCount,
                        onSelectCategory: (cat) {
                          _clearMonitorSearch();
                          _setState(() {
                            _monitorCategory = cat;
                            _selectedMonitorRecordUuid = null;
                          });
                        },
                      );

                      return SingleChildScrollView(
                        padding: EdgeInsets.fromLTRB(
                          hPad,
                          topOffset,
                          hPad,
                          bottomPad,
                        ),
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            minHeight:
                                (constraints.maxHeight - topOffset - bottomPad)
                                    .clamp(0.0, double.infinity),
                          ),
                          child: Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 920),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  heroCard,
                                  const SizedBox(height: 18),
                                  metricGrid,
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
          if (!isDesktopShell)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: _buildMonitorFloatingHeader(context, health),
            ),
        ],
      ),
    );
  }

  void _clearMonitorSearch() {
    _monitorSearchController.clear();
    _monitorSearchFocusNode.unfocus();
    if (_monitorSearchExpanded || _monitorSearchQuery.isNotEmpty) {
      _setState(() {
        _monitorSearchExpanded = false;
        _monitorSearchQuery = '';
      });
    }
  }

  Widget _buildMonitorFloatingHeader(
    BuildContext context,
    rust.PasswordHealth? health,
  ) {
    final category = _monitorCategory;
    final supportsSearch =
        category != null && category != _MonitorCategory.noTwoFactor;
    final isExpanded =
        supportsSearch &&
        (_monitorSearchExpanded || _monitorSearchQuery.isNotEmpty);

    if (!isExpanded) {
      return FloatingPillHeader(
        title: category == null
            ? 'Security Monitor'
            : _monitorCategoryTitle(category, health),
        showBackButton: category != null,
        backTooltip: 'Back to Security Monitor',
        onBack: () {
          _clearMonitorSearch();
          _setState(() {
            _monitorCategory = null;
            _selectedMonitorRecordUuid = null;
          });
        },
        trailing: supportsSearch
            ? FloatingGlassIconButton(
                icon: Icons.search_rounded,
                tooltip: 'Search list',
                onTap: () {
                  _setState(() => _monitorSearchExpanded = true);
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) _monitorSearchFocusNode.requestFocus();
                  });
                },
              )
            : null,
      );
    }

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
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
            blurRadius: skipBlur ? 4 : 14,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: TextField(
        controller: _monitorSearchController,
        focusNode: _monitorSearchFocusNode,
        textAlignVertical: TextAlignVertical.center,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w500,
          color: isDark ? Colors.white : AppColors.mainBlack,
        ),
        onChanged: (q) {
          noteUserInteraction?.call();
          _setState(() => _monitorSearchQuery = q);
        },
        decoration: InputDecoration(
          isDense: true,
          filled: false,
          fillColor: Colors.transparent,
          hintText: 'Search ${_monitorCategoryTitle(category, health)}…',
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
          suffixIcon: _monitorSearchQuery.isNotEmpty
              ? IconButton(
                  icon: const Icon(Icons.clear_rounded, size: 18),
                  color: isDark ? Colors.white70 : Colors.black87,
                  padding: EdgeInsets.zero,
                  onPressed: () {
                    _monitorSearchController.clear();
                    _setState(() => _monitorSearchQuery = '');
                  },
                )
              : null,
        ),
      ),
    );

    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Row(
          children: [
            FloatingGlassIconButton(
              icon: Icons.arrow_back_rounded,
              tooltip: 'Close search',
              onTap: _clearMonitorSearch,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(AppRadius.lg),
                child: skipBlur
                    ? field
                    : BackdropFilter(
                        filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                        child: field,
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCategoryEmpty(BuildContext context, String message) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.check_circle_outline_rounded,
              size: 40,
              color: AppColors.success,
            ),
            const SizedBox(height: 12),
            Text(
              message,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Nothing needs attention in this category.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
