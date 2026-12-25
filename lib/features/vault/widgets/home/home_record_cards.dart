part of '../../screens/vault_home_screen.dart';

// Vault home: record and type-count cards, empty state and warning info.

class _VaultRecordCard extends StatelessWidget {
  final rust.RecordListItem record;
  final ColorScheme scheme;
  final VoidCallback onTap;

  const _VaultRecordCard({
    required this.record,
    required this.scheme,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isCard = record.recordType == 'card';
    final subtitle = isCard
        ? (record.cardBrand ?? 'Payment card')
        : record.username.trim().isNotEmpty
        ? record.username
        : _recordTypeLabel(record.recordType);
    final icon = switch (record.recordType) {
      'card' => Icons.credit_card_outlined,
      'identity' => Icons.badge_outlined,
      'authenticator' => Icons.pin_outlined,
      'secure_note' => Icons.sticky_note_2_outlined,
      'ssh_key' => Icons.terminal_outlined,
      'wifi' => Icons.wifi_outlined,
      'database' => Icons.storage_outlined,
      'api_credential' => Icons.api_outlined,
      'environment' => Icons.data_object_outlined,
      'passkey' => Icons.vpn_key_outlined,
      _ => Icons.key_outlined,
    };
    final tone = scheme.onSurface;

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isAndroid = !kIsWeb && Platform.isAndroid;

    return Card(
      margin: const EdgeInsets.fromLTRB(14, 4, 14, 6),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      color: Colors.transparent,
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      child: Container(
        decoration: BoxDecoration(
          color: isDark
              ? AppPalette.surfaceDark.withValues(
                  alpha: isAndroid ? 0.96 : 0.88,
                )
              : Colors.white.withValues(alpha: isAndroid ? 0.98 : 0.94),
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(
            color: isDark
                ? Colors.white.withValues(alpha: 0.16)
                : Colors.black.withValues(alpha: 0.09),
            width: 1.2,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.07),
              blurRadius: isAndroid ? 4 : 16,
              offset: Offset(0, isAndroid ? 1 : 4),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              child: Row(
                children: [
                  if (record.recordType != 'login')
                    CircleAvatar(
                      radius: 24,
                      backgroundColor: tone.withValues(alpha: 0.14),
                      child: Icon(icon, color: tone),
                    )
                  else
                    VaultFavicon(
                      url: record.primaryUri,
                      title: record.title,
                      size: 48,
                    ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          formatRecordTitle(
                            record.title,
                            fallback: _recordTypeLabel(record.recordType),
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                        if ((record.primaryUri ?? record.primaryUri ?? '')
                                .trim()
                                .isNotEmpty &&
                            !isCard) ...[
                          const SizedBox(height: 3),
                          Builder(
                            builder: (_) {
                              final uriInfo = formatUriDisplay(
                                (record.primaryUri ?? record.primaryUri)!,
                              );
                              return Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (uriInfo.isApp) ...[
                                    Icon(
                                      uriInfo.isAndroidApp
                                          ? Icons.android_rounded
                                          : Icons.phone_iphone_rounded,
                                      size: 13,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                    const SizedBox(width: 4),
                                  ] else if (uriInfo.isInsecureHttp) ...[
                                    const Tooltip(
                                      message: 'Insecure HTTP link',
                                      child: Icon(
                                        Icons.lock_open_rounded,
                                        size: 13,
                                        color: AppColors.warningStrong,
                                      ),
                                    ),
                                    const SizedBox(width: 4),
                                  ],
                                  Flexible(
                                    child: Text(
                                      uriInfo.display,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall
                                          ?.copyWith(
                                            color: scheme.onSurfaceVariant,
                                          ),
                                    ),
                                  ),
                                ],
                              );
                            },
                          ),
                        ],
                        // The live 2FA code lives in the row itself: reaching it
                        // through the detail screen is exactly the friction this
                        // list should not have. Tap copies; the ring counts the
                        // current step down.
                        if (hasTwoFactor(record)) ...[
                          const SizedBox(height: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? Colors.white.withValues(alpha: 0.06)
                                  : Colors.black.withValues(alpha: 0.04),
                              borderRadius: BorderRadius.circular(AppRadius.md),
                              border: Border.all(
                                color: isDark
                                    ? Colors.white.withValues(alpha: 0.10)
                                    : Colors.black.withValues(alpha: 0.06),
                                width: 1,
                              ),
                            ),
                            child: TotpListCode(uuid: record.uuid),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (hasFavorite(record) || hasPasskey(record) || isCard) ...[
                    const SizedBox(width: 8),
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (hasFavorite(record))
                          const Icon(
                            Icons.star_rounded,
                            size: 20,
                            color: AppColors.favorite,
                          ),
                        if (hasPasskey(record))
                          const Padding(
                            padding: EdgeInsets.only(top: 2),
                            child: Icon(
                              Icons.vpn_key_outlined,
                              size: 16,
                              color: AppColors.passkey,
                            ),
                          ),
                        if (isCard)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Icon(
                              Icons.credit_card_outlined,
                              size: 16,
                              color: scheme.secondary,
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _recordTypeLabel(String type) => switch (type) {
    'secure_note' => 'Secure note',
    'ssh_key' => 'SSH key',
    'api_credential' => 'API credential',
    'environment' => 'Environment',
    'authenticator' => 'Authenticator',
    'passkey' => 'Passkey',
    _ => 'Login',
  };
}

class _TypeCountCard extends StatelessWidget {
  final String label;
  final int count;
  final IconData icon;
  final Color tone;
  final VoidCallback onTap;

  const _TypeCountCard({
    required this.label,
    required this.count,
    required this.icon,
    required this.tone,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isAndroid = !kIsWeb && Platform.isAndroid;

    return Card(
      elevation: 0,
      color: Colors.transparent,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      clipBehavior: Clip.antiAlias,
      child: Container(
        decoration: BoxDecoration(
          color: isDark
              ? AppPalette.surfaceDark.withValues(
                  alpha: isAndroid ? 0.96 : 0.88,
                )
              : Colors.white.withValues(alpha: isAndroid ? 0.98 : 0.94),
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(
            color: isDark
                ? Colors.white.withValues(alpha: 0.16)
                : Colors.black.withValues(alpha: 0.09),
            width: 1.2,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.38 : 0.07),
              blurRadius: isAndroid ? 4 : 18,
              offset: Offset(0, isAndroid ? 1 : 4),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(AppRadius.lg),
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
                        color: tone.withValues(alpha: isDark ? 0.20 : 0.12),
                        borderRadius: BorderRadius.circular(AppRadius.md),
                        border: Border.all(
                          color: tone.withValues(alpha: isDark ? 0.30 : 0.18),
                          width: 1,
                        ),
                      ),
                      child: Icon(icon, color: tone, size: 18),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '$count',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.5,
                        color: isDark ? Colors.white : AppColors.mainBlack,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      label,
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.2,
                        color: isDark
                            ? Colors.white.withValues(alpha: 0.70)
                            : Colors.black.withValues(alpha: 0.65),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  final bool isFiltered;

  /// True while the vault holds no folder at all: there is nowhere to put an
  /// item yet, so the one action worth offering is making a folder.
  final bool needsFolder;
  final VoidCallback onAdd;
  final VoidCallback onCreateFolder;

  const _EmptyState({
    required this.isFiltered,
    required this.needsFolder,
    required this.onAdd,
    required this.onCreateFolder,
  });

  @override
  Widget build(BuildContext context) {
    final tone = Theme.of(context).colorScheme.onSurfaceVariant;
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          needsFolder
              ? Icon(Icons.create_new_folder_outlined, size: 72, color: tone)
              : AppLogo(size: 64, color: tone),
          const SizedBox(height: 16),
          Text(
            isFiltered
                ? 'No results found.'
                : needsFolder
                ? 'No folders yet.'
                : 'No items yet.',
            style: TextStyle(fontSize: 18, color: tone),
          ),
          if (needsFolder && !isFiltered) ...[
            const SizedBox(height: 8),
            Text(
              'Add a folder to start filling your vault.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: tone),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: onCreateFolder,
              icon: const Icon(Icons.add),
              label: const Text('Add folder'),
            ),
          ] else if (!isFiltered) ...[
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: onAdd,
              icon: const Icon(Icons.add),
              label: const Text('Add your first item'),
            ),
          ],
        ],
      ),
    );
  }
}

class _RecordWarningInfo {
  final int severity; // 3=weak/critical, 2=reused/expiring, 1=old
  final IconData icon;
  final String tooltip;

  const _RecordWarningInfo({
    required this.severity,
    required this.icon,
    required this.tooltip,
  });

  Color color(bool isDark) {
    return switch (severity) {
      3 => isDark ? AppPalette.redDark : AppPalette.redLight,
      2 => isDark ? const Color(0xFFF59E0B) : AppPalette.amberLight,
      _ => isDark ? Color(0xFF9A9AA0) : const Color(0xFF6B6B70),
    };
  }
}
