part of '../../screens/record_detail_screen.dart';

// Record detail: floating glass actions, loading skeleton, leading button
// and small formatting helpers.

extension _RecordDetailChrome on _RecordDetailScreenState {
  Widget _buildFloatingGlassIconButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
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

  Widget _buildFloatingGlassActions({required List<Widget> children}) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final skipBlur = !kIsWeb && Platform.isAndroid;
    final bar = Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 4),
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
      child: Material(
        color: Colors.transparent,
        child: Row(mainAxisSize: MainAxisSize.min, children: children),
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: skipBlur
          ? bar
          : BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
              child: bar,
            ),
    );
  }

  Widget _buildDetailSkeleton(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bone = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : Colors.black.withValues(alpha: 0.06);

    Widget boneBox({
      double? width,
      required double height,
      double radius = 10,
    }) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: bone,
        borderRadius: BorderRadius.circular(radius),
      ),
    );

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 580),
        child: ListView(
          padding: EdgeInsets.fromLTRB(
            16,
            MediaQuery.paddingOf(context).top + 72,
            16,
            32,
          ),
          children: [
            Center(
              child: Column(
                children: [
                  boneBox(width: 56, height: 56, radius: 16),
                  const SizedBox(height: 14),
                  boneBox(width: 180, height: 22, radius: 8),
                  const SizedBox(height: 8),
                  boneBox(width: 120, height: 14, radius: 6),
                ],
              ),
            ),
            const SizedBox(height: 24),
            for (var i = 0; i < 3; i++)
              _frostedCard(
                context: context,
                margin: const EdgeInsets.symmetric(vertical: 6),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      boneBox(width: 72, height: 11, radius: 5),
                      const SizedBox(height: 8),
                      boneBox(width: i == 1 ? 140 : 210, height: 16, radius: 6),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildLeadingActionButton(BuildContext context) {
    if (widget.embedded) {
      if (widget.onClose == null) return const SizedBox.shrink();
      return _buildFloatingGlassIconButton(
        icon: Icons.close_rounded,
        tooltip: 'Close',
        onTap: widget.onClose!,
      );
    }
    return _buildFloatingGlassIconButton(
      icon: Icons.arrow_back,
      tooltip: 'Back',
      onTap: () => Navigator.maybePop(context),
    );
  }

  int _passwordStrengthSegments(String password) {
    if (password.isEmpty) return 0;
    var score = 0;
    if (password.length >= 8) score++;
    if (password.length >= 14) score++;
    final hasLower = password.contains(RegExp(r'[a-z]'));
    final hasUpper = password.contains(RegExp(r'[A-Z]'));
    final hasDigit = password.contains(RegExp(r'[0-9]'));
    final hasSymbol = password.contains(RegExp(r'[^a-zA-Z0-9]'));
    final classes =
        (hasLower ? 1 : 0) +
        (hasUpper ? 1 : 0) +
        (hasDigit ? 1 : 0) +
        (hasSymbol ? 1 : 0);
    if (classes >= 2) score++;
    if (classes >= 3 && password.length >= 12) score++;
    return score.clamp(1, 4);
  }

  String _formatModifiedDate(int epochSecondsOrMillis) {
    if (epochSecondsOrMillis <= 0) return '';
    final millis = epochSecondsOrMillis > 1000000000000
        ? epochSecondsOrMillis
        : epochSecondsOrMillis * 1000;
    final dt = DateTime.fromMillisecondsSinceEpoch(millis).toLocal();
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return 'Modified ${months[dt.month - 1]} ${dt.day}, ${dt.year}';
  }
}
