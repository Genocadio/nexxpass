part of '../../screens/vault_home_screen.dart';

// Vault home: password-health grid, cards, rows and section titles.

class _MonitorGrid extends StatelessWidget {
  final int leakedCount;
  final int weakCount;
  final int reusedCount;
  final int staleCount;
  final int expiringCardsCount;
  final int noTwoFactorCount;
  final int strongCount;
  final ValueChanged<_MonitorCategory> onSelectCategory;

  const _MonitorGrid({
    required this.leakedCount,
    required this.weakCount,
    required this.reusedCount,
    required this.staleCount,
    required this.expiringCardsCount,
    required this.noTwoFactorCount,
    required this.strongCount,
    required this.onSelectCategory,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    final items = [
      (
        _MonitorCategory.leaked,
        'Leaked Passwords',
        'Seen in breaches',
        leakedCount,
        Icons.gpp_bad_outlined,
        leakedCount > 0 ? scheme.error : AppColors.success,
      ),
      (
        _MonitorCategory.weak,
        'Weak Passwords',
        'Easy to guess',
        weakCount,
        Icons.warning_amber_rounded,
        weakCount > 0 ? scheme.error : AppColors.success,
      ),
      (
        _MonitorCategory.reused,
        'Reused Passwords',
        'Shared credentials',
        reusedCount,
        Icons.copy_all_outlined,
        reusedCount > 0 ? AppColors.attention : AppColors.success,
      ),
      (
        _MonitorCategory.stale,
        'Stale (>90 days)',
        'Needs rotation',
        staleCount,
        Icons.history_outlined,
        staleCount > 0 ? AppColors.warningStrong : AppColors.success,
      ),
      (
        _MonitorCategory.expiring,
        'Expiring Cards',
        'Needs renewal',
        expiringCardsCount,
        Icons.credit_card_off_outlined,
        expiringCardsCount > 0 ? AppColors.warningStrong : AppColors.success,
      ),
      (
        _MonitorCategory.noTwoFactor,
        'Without 2FA',
        'Single-factor logins',
        noTwoFactorCount,
        Icons.shield_outlined,
        noTwoFactorCount > 0 ? scheme.onSurfaceVariant : AppColors.success,
      ),
      (
        null,
        'Strong Logins',
        'Well protected',
        strongCount,
        Icons.verified_user_outlined,
        AppColors.success,
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 600 ? 3 : 2;
        const spacing = 14.0;
        final itemWidth =
            (constraints.maxWidth - spacing * (columns - 1)) / columns;
        return Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: [
            for (final (category, label, hint, count, icon, tone) in items)
              SizedBox(
                width: itemWidth,
                child: Card(
                  margin: EdgeInsets.zero,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: AppRadius.radiusMd,
                    side: BorderSide(
                      color: tone.withValues(alpha: 0.18),
                      width: 1,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: category == null
                        ? null
                        : () => onSelectCategory(category),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              _ToneAvatar(icon: icon, tone: tone, size: 36),
                              if (category != null)
                                Icon(
                                  Icons.chevron_right_rounded,
                                  size: 20,
                                  color: scheme.onSurfaceVariant.withValues(
                                    alpha: 0.65,
                                  ),
                                )
                              else
                                Icon(
                                  Icons.check_circle_rounded,
                                  size: 18,
                                  color: AppColors.success.withValues(
                                    alpha: 0.85,
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Text(
                            '$count',
                            style: TextStyle(
                              fontSize: 26,
                              fontWeight: FontWeight.w800,
                              color: tone,
                              height: 1.0,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            label,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            hint,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Arranges Security Monitor cards in a responsive multi-column grid on
/// tablet and desktop so rows never stretch awkwardly across wide screens.
class _ResponsiveMonitorCards extends StatelessWidget {
  final List<Widget> children;

  const _ResponsiveMonitorCards({required this.children});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final columns = w >= 600 ? 2 : 1;
        const spacing = 12.0;
        final itemWidth = (w - spacing * (columns - 1)) / columns;
        return Wrap(
          spacing: spacing,
          runSpacing: 10,
          children: [
            for (final child in children)
              SizedBox(width: itemWidth, child: child),
          ],
        );
      },
    );
  }
}

/// The tinted chip that gives a monitor row a face instead of a bare
/// leading blank, so the card reads as an object rather than a line of text.
class _ToneAvatar extends StatelessWidget {
  final IconData icon;
  final Color tone;
  final double size;
  const _ToneAvatar({required this.icon, required this.tone, this.size = 40});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.14),
        borderRadius: AppRadius.radiusSm,
      ),
      child: Icon(icon, size: size * 0.5, color: tone),
    );
  }
}

/// One flagged record on the Monitor: what it is, what is wrong with it and
/// where to go to fix it — a card with a face, not text with an arrow.
class _MonitorRow extends StatelessWidget {
  final IconData icon;
  final Color tone;
  final String title;
  final String subtitle;
  final Color? subtitleColor;
  final FontWeight? subtitleWeight;
  final EdgeInsetsGeometry margin;
  final bool selected;
  final VoidCallback onTap;

  const _MonitorRow({
    required this.icon,
    required this.tone,
    required this.title,
    required this.subtitle,
    this.subtitleColor,
    this.subtitleWeight,
    this.margin = const EdgeInsets.symmetric(vertical: 4),
    this.selected = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      margin: margin,
      color: selected ? scheme.primary.withValues(alpha: 0.12) : null,
      shape: RoundedRectangleBorder(
        borderRadius: AppRadius.radiusMd,
        side: selected
            ? BorderSide(color: scheme.primary.withValues(alpha: 0.45))
            : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        borderRadius: AppRadius.radiusMd,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              _ToneAvatar(icon: icon, tone: tone),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: subtitleColor ?? scheme.onSurfaceVariant,
                        fontWeight: subtitleWeight,
                        height: 1.3,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                Icons.chevron_right,
                size: 20,
                color: scheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final Color tone;

  const _SectionTitle({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.tone,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 19, color: tone),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  title,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
