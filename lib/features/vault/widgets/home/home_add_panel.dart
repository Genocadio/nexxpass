part of '../../screens/vault_home_screen.dart';

// Vault home: the desktop add panel and recent cards.

const _addTypeOptions = <_AddTypeOption>[
  _AddTypeOption(type: 'login', label: 'Login', icon: Icons.password_rounded),
  _AddTypeOption(
    type: 'card',
    label: 'Payment Card',
    icon: Icons.credit_card_rounded,
  ),
  _AddTypeOption(
    type: 'identity',
    label: 'Identity',
    icon: Icons.badge_rounded,
  ),
  _AddTypeOption(
    type: 'authenticator',
    label: 'Authenticator (2FA)',
    icon: Icons.lock_clock_rounded,
  ),
  _AddTypeOption(
    type: 'wifi',
    label: 'Wi-Fi',
    icon: Icons.wifi_password_rounded,
  ),
  _AddTypeOption(
    type: 'sshKey',
    label: 'SSH Key',
    icon: Icons.terminal_rounded,
  ),
  _AddTypeOption(
    type: 'apiCredential',
    label: 'API',
    icon: Icons.webhook_rounded,
  ),
  _AddTypeOption(
    type: 'secureNote',
    label: 'Secure Note',
    icon: Icons.note_alt_rounded,
  ),
  _AddTypeOption(type: 'database', label: 'Database', icon: Icons.dns_rounded),
  _AddTypeOption(
    type: 'environment',
    label: 'Environment',
    icon: Icons.data_object_rounded,
  ),
];

class _AddTypeOption {
  final String type;
  final String label;
  final IconData icon;

  const _AddTypeOption({
    required this.type,
    required this.label,
    required this.icon,
  });

  /// Neutral: types are told apart by icon (see [AppColors.forRecordType]).
  Color tone(bool isDark) => AppPalette.ink(isDark);
}

class _DesktopAddPanel extends StatefulWidget {
  final double width;
  final double maxHeight;
  final String? initialFolderUuid;

  const _DesktopAddPanel({
    required this.width,
    required this.maxHeight,
    required this.initialFolderUuid,
  });

  @override
  State<_DesktopAddPanel> createState() => _DesktopAddPanelState();
}

class _DesktopAddPanelState extends State<_DesktopAddPanel> {
  String? _selectedType;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Material(
      color: Colors.transparent,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: _maybeBlur(
          sigma: 24,
          child: Container(
            width: widget.width,
            constraints: BoxConstraints(maxHeight: widget.maxHeight),
            decoration: BoxDecoration(
              color: isDark
                  ? AppPalette.surfaceDark.withValues(alpha: 0.94)
                  : Colors.white.withValues(alpha: 0.96),
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.14)
                    : Colors.black.withValues(alpha: 0.10),
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.38 : 0.14),
                  blurRadius: 28,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            child: _selectedType == null
                ? _buildTypeSelector(context, isDark)
                : SizedBox(
                    width: widget.width,
                    height: widget.maxHeight,
                    child: RecordEditScreen(
                      key: ValueKey(_selectedType),
                      uuid: null,
                      initialKind: _selectedType,
                      initialFolderUuid: widget.initialFolderUuid,
                      embedded: true,
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildTypeSelector(BuildContext context, bool isDark) {
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                Icons.add_circle_outline_rounded,
                size: 19,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Add to Vault',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      'Select an item type',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Close',
                visualDensity: VisualDensity.compact,
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close_rounded, size: 19),
              ),
            ],
          ),
          const SizedBox(height: 12),
          GridView.count(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            crossAxisCount: 3,
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            childAspectRatio: 1.0,
            children: [
              for (final option in _addTypeOptions)
                _AddOptionCard(
                  icon: option.icon,
                  title: option.label,
                  tone: option.tone(isDark),
                  onTap: () => setState(() => _selectedType = option.type),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _AddOptionCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final Color tone;
  final VoidCallback onTap;

  const _AddOptionCard({
    required this.icon,
    required this.title,
    required this.tone,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: Material(
        color: isDark
            ? Colors.white.withValues(alpha: 0.055)
            : Colors.black.withValues(alpha: 0.035),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.lg),
          side: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.10)
                : Colors.black.withValues(alpha: 0.07),
            width: 1,
          ),
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          splashColor: tone.withValues(alpha: 0.16),
          highlightColor: tone.withValues(alpha: 0.08),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        tone.withValues(alpha: isDark ? 0.26 : 0.20),
                        tone.withValues(alpha: isDark ? 0.10 : 0.06),
                      ],
                    ),
                    border: Border.all(
                      color: tone.withValues(alpha: isDark ? 0.40 : 0.30),
                      width: 1.2,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: tone.withValues(alpha: isDark ? 0.22 : 0.14),
                        blurRadius: 10,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  child: Center(child: Icon(icon, color: tone, size: 24)),
                ),
                const SizedBox(height: 8),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 12,
                    letterSpacing: -0.2,
                    height: 1.15,
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.94)
                        : Colors.black.withValues(alpha: 0.88),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One record on the dashboard's Recent strip: a compact card answering
/// "where is the thing I just used" without opening a list page.
class _RecentCard extends StatelessWidget {
  final rust.RecordListItem record;
  final ColorScheme scheme;
  const _RecentCard({required this.record, required this.scheme});

  @override
  Widget build(BuildContext context) {
    final isCard = record.recordType == 'card';
    final subtitle = isCard
        ? (record.cardBrand ?? 'Payment card')
        : record.username.trim().isNotEmpty
        ? record.username
        : _recordTypeLabel(record.recordType);
    final tone = scheme.onSurface;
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

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final skipBlur = !kIsWeb && Platform.isAndroid;
    final card = Container(
      decoration: BoxDecoration(
        color: isDark
            ? AppPalette.surfaceDark.withValues(alpha: skipBlur ? 0.94 : 0.82)
            : Colors.white.withValues(alpha: skipBlur ? 0.96 : 0.90),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.16)
              : Colors.black.withValues(alpha: 0.09),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.30 : 0.06),
            blurRadius: 14,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.md),
          onTap: () => context.push('/vault/record/${record.uuid}'),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            child: Row(
              children: [
                if (record.recordType == 'login')
                  VaultFavicon(
                    url: record.primaryUri,
                    title: record.title,
                    size: 36,
                  )
                else
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: tone.withValues(alpha: isDark ? 0.20 : 0.14),
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      border: Border.all(
                        color: tone.withValues(alpha: isDark ? 0.30 : 0.18),
                        width: 1,
                      ),
                    ),
                    child: Icon(icon, color: tone, size: 18),
                  ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        formatRecordTitle(
                          record.title,
                          fallback: _recordTypeLabel(record.recordType),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: isDark ? Colors.white : AppColors.mainBlack,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: isDark
                              ? Colors.white.withValues(alpha: 0.55)
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    return SizedBox(
      width: 168,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: skipBlur
            ? card
            : BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                child: card,
              ),
      ),
    );
  }

  static String _recordTypeLabel(String type) => switch (type) {
    'secure_note' => 'Secure note',
    'ssh_key' => 'SSH key',
    'api_credential' => 'API credential',
    'environment' => 'Environment',
    'authenticator' => 'Authenticator',
    'passkey' => 'Passkey',
    _ => 'Login',
  };
}
