part of '../../screens/record_edit_screen.dart';

// Record editor: record-kind grid and dropdown, floating save button and
// shared section chrome.

extension _RecordEditKindSelector on _RecordEditScreenState {
  Future<void> _showKindGridSelector(BuildContext context) async {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primaryBlack = isDark ? Colors.white : const Color(0xFF111114);

    final selected = await showGeneralDialog<_RecordKind>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Dismiss',
      barrierColor: Colors.black.withValues(alpha: 0.4),
      transitionDuration: const Duration(milliseconds: 180),
      pageBuilder: (ctx, _, _) {
        return Center(
          child: Material(
            color: Colors.transparent,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadius.lg),
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
                      decoration: BoxDecoration(
                        color: isDark
                            ? AppPalette.surfaceDark.withValues(alpha: 0.94)
                            : Colors.white.withValues(alpha: 0.95),
                        borderRadius: BorderRadius.circular(AppRadius.lg),
                        border: Border.all(
                          color: isDark
                              ? Colors.white.withValues(alpha: 0.12)
                              : Colors.black.withValues(alpha: 0.08),
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(
                              alpha: isDark ? 0.4 : 0.12,
                            ),
                            blurRadius: 24,
                            offset: const Offset(0, 8),
                          ),
                        ],
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Icons.grid_view_rounded,
                                size: 18,
                                color: primaryBlack,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                'Item Type',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                  color: isDark
                                      ? Colors.white
                                      : const Color(0xFF111114),
                                ),
                              ),
                              const Spacer(),
                              IconButton(
                                icon: const Icon(Icons.close_rounded, size: 20),
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(
                                  minWidth: 32,
                                  minHeight: 32,
                                ),
                                onPressed: () => Navigator.of(ctx).pop(),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          GridView.count(
                            crossAxisCount: 3,
                            shrinkWrap: true,
                            physics: const NeverScrollableScrollPhysics(),
                            mainAxisSpacing: 8,
                            crossAxisSpacing: 8,
                            childAspectRatio: 0.96,
                            children: [
                              for (final entry in _kCreatableKinds)
                                _buildGridTile(
                                  ctx,
                                  entry.$1,
                                  entry.$2,
                                  entry.$3,
                                  isDark,
                                  primaryBlack,
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
      transitionBuilder: (ctx, anim, _, child) {
        return FadeTransition(
          opacity: anim,
          child: ScaleTransition(
            scale: CurvedAnimation(parent: anim, curve: Curves.easeOutBack),
            child: child,
          ),
        );
      },
    );

    if (selected != null && selected != _kind && mounted) {
      _setState(() {
        _kind = selected;
        _touch();
      });
    }
  }

  Widget _buildGridTile(
    BuildContext ctx,
    _RecordKind kind,
    IconData icon,
    String label,
    bool isDark,
    Color primaryBlack,
  ) {
    final isSelected = _kind == kind;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.md),
        onTap: () => Navigator.of(ctx).pop(kind),
        child: Container(
          decoration: BoxDecoration(
            color: isSelected
                ? (isDark
                      ? Colors.white.withValues(alpha: 0.16)
                      : const Color(0xFF111114).withValues(alpha: 0.08))
                : (isDark
                      ? Colors.white.withValues(alpha: 0.04)
                      : Colors.black.withValues(alpha: 0.03)),
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(
              color: isSelected
                  ? primaryBlack.withValues(alpha: 0.6)
                  : (isDark
                        ? Colors.white.withValues(alpha: 0.08)
                        : Colors.black.withValues(alpha: 0.06)),
              width: isSelected ? 1.5 : 1.0,
            ),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: isSelected
                      ? primaryBlack
                      : (isDark
                            ? Colors.white.withValues(alpha: 0.08)
                            : const Color(0xFF111114).withValues(alpha: 0.05)),
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: Icon(
                  icon,
                  size: 20,
                  color: isSelected
                      ? (isDark ? const Color(0xFF111114) : Colors.white)
                      : primaryBlack,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                  color: isDark ? Colors.white : const Color(0xFF111114),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildKindDropdown(
    BuildContext context,
    bool isDark,
    Color primaryBlack,
  ) {
    final currentKindName = switch (_kind) {
      _RecordKind.login => 'Login',
      _RecordKind.card => 'Card',
      _RecordKind.identity => 'Identity',
      _RecordKind.authenticator => 'Authenticator',
      _RecordKind.secureNote => 'Secure Note',
      _RecordKind.sshKey => 'SSH Key',
      _RecordKind.wifi => 'Wi-Fi',
      _RecordKind.database => 'Database',
      _RecordKind.apiCredential => 'API Credential',
      _RecordKind.environment => 'Environment',
      _RecordKind.passkey => 'Passkey',
    };
    final currentKindIcon = switch (_kind) {
      _RecordKind.login => Icons.key_rounded,
      _RecordKind.card => Icons.credit_card_rounded,
      _RecordKind.identity => Icons.badge_rounded,
      _RecordKind.authenticator => Icons.lock_clock_rounded,
      _RecordKind.secureNote => Icons.sticky_note_2_rounded,
      _RecordKind.sshKey => Icons.terminal_rounded,
      _RecordKind.wifi => Icons.wifi_rounded,
      _RecordKind.database => Icons.storage_rounded,
      _RecordKind.apiCredential => Icons.api_rounded,
      _RecordKind.environment => Icons.data_object_rounded,
      _RecordKind.passkey => Icons.fingerprint_rounded,
    };

    final skipBlur = !kIsWeb && Platform.isAndroid;
    final pill = Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 18),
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
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(currentKindIcon, size: 18, color: primaryBlack),
          const SizedBox(width: 8),
          Text(
            currentKindName,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 15,
              color: primaryBlack,
            ),
          ),
          const SizedBox(width: 6),
          Icon(
            Icons.keyboard_arrow_down_rounded,
            size: 18,
            color: primaryBlack.withValues(alpha: 0.7),
          ),
        ],
      ),
    );

    return Tooltip(
      message: 'Switch item type',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.lg),
          onTap: () => _showKindGridSelector(context),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.lg),
            child: skipBlur
                ? pill
                : BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                    child: pill,
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildFloatingSaveButton(
    BuildContext context,
    bool isDark,
    Color primaryBlack,
    Color onPrimaryBlack,
    bool hasTotpData,
  ) {
    final skipBlur = !kIsWeb && Platform.isAndroid;
    final button = Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        color: isDark
            ? AppPalette.surfaceDark.withValues(alpha: skipBlur ? 0.94 : 0.6)
            : Colors.white.withValues(alpha: skipBlur ? 0.96 : 0.65),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.22)
              : Colors.black.withValues(alpha: 0.14),
          width: 1.5,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.12),
            blurRadius: 16,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      padding: const EdgeInsets.all(4),
      child: _isAuthenticator && !hasTotpData && qrScanSupported
          ? FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                backgroundColor: primaryBlack,
                foregroundColor: onPrimaryBlack,
                padding: EdgeInsets.symmetric(
                  horizontal: widget.embedded ? 16 : 24,
                  vertical: 12,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.lg),
                ),
                elevation: 0,
              ),
              onPressed: _scanQrCode,
              icon: const Icon(Icons.qr_code_scanner, size: 20),
              label: const Text(
                'Scan QR code',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
              ),
            )
          : FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: primaryBlack,
                foregroundColor: onPrimaryBlack,
                padding: EdgeInsets.symmetric(
                  horizontal: widget.embedded ? 16 : 28,
                  vertical: 12,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.lg),
                ),
                elevation: 0,
              ),
              onPressed: _loadFailed || _saving ? null : _save,
              icon: const Icon(Icons.check, size: 20),
              label: const Text(
                'Save',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
              ),
            ),
    );
    return RepaintBoundary(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: skipBlur
            ? button
            : BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                child: button,
              ),
      ),
    );
  }

  Widget _buildFrostedSectionCard({
    required BuildContext context,
    required Widget child,
    EdgeInsetsGeometry padding = const EdgeInsets.symmetric(
      horizontal: 14,
      vertical: 12,
    ),
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final skipBlur = !kIsWeb && Platform.isAndroid;
    final card = Container(
      width: double.infinity,
      padding: padding,
      decoration: BoxDecoration(
        color: isDark
            ? AppPalette.surfaceDark.withValues(alpha: skipBlur ? 0.94 : 0.75)
            : Colors.white.withValues(alpha: skipBlur ? 0.96 : 0.82),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.08)
              : Colors.black.withValues(alpha: 0.06),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.25 : 0.04),
            blurRadius: skipBlur ? 4 : 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Material(color: Colors.transparent, child: child),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: skipBlur
          ? card
          : BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
              child: card,
            ),
    );
  }

  Widget _sectionTitle(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text,
      style: Theme.of(context).textTheme.titleSmall
          ?.copyWith(fontWeight: FontWeight.bold),
    ),
  );

  /// An ISO-8601 date field: the value stays a `YYYY-MM-DD` string the core
  /// can parse for expiry reminders, and the picker writes it in that shape.
  Widget _dateField(TextEditingController controller, String label) {
    return TextField(
      controller: controller,
      keyboardType: TextInputType.datetime,
      decoration: InputDecoration(
        labelText: label,
        hintText: 'YYYY-MM-DD',
        suffixIcon: IconButton(
          icon: const Icon(Icons.calendar_today_outlined, size: 18),
          tooltip: 'Pick a date',
          onPressed: () async {
            final now = DateTime.now();
            final parsed = DateTime.tryParse(controller.text.trim());
            final picked = await showDatePicker(
              context: context,
              initialDate: parsed ?? now,
              firstDate: DateTime(1900),
              lastDate: DateTime(2100),
            );
            if (picked == null || !mounted) return;
            final month = picked.month.toString().padLeft(2, '0');
            final day = picked.day.toString().padLeft(2, '0');
            controller.text = '${picked.year}-$month-$day';
          },
        ),
      ),
    );
  }
}

const _kCreatableKinds = <(_RecordKind, IconData, String)>[
  (_RecordKind.login, Icons.key_rounded, 'Login'),
  (_RecordKind.card, Icons.credit_card_rounded, 'Card'),
  (_RecordKind.identity, Icons.badge_rounded, 'Identity'),
  (_RecordKind.authenticator, Icons.lock_clock_rounded, 'Authenticator'),
  (_RecordKind.secureNote, Icons.sticky_note_2_rounded, 'Secure Note'),
  (_RecordKind.sshKey, Icons.terminal_rounded, 'SSH Key'),
  (_RecordKind.wifi, Icons.wifi_rounded, 'Wi-Fi'),
  (_RecordKind.database, Icons.storage_rounded, 'Database'),
  (_RecordKind.apiCredential, Icons.api_rounded, 'API Credential'),
  (_RecordKind.environment, Icons.data_object_rounded, 'Environment'),
];
