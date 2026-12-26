part of '../../screens/record_edit_screen.dart';

// Record editor: the shared look of the macOS layout.

/// The input, round button, label row and kind chip every section of the
/// macOS editor uses, themed for light or dark.
class _MacosEditorKit {
  const _MacosEditorKit({
    required this.state,
    required this.scheme,
    required this.isDark,
    required this.accent,
  });

  final _RecordEditScreenState state;
  final ColorScheme scheme;
  final bool isDark;
  final Color accent;

  Widget fieldInput({
    required TextEditingController controller,
    required String hint,
    bool obscure = false,
    bool mono = false,
    int maxLines = 1,
    TextInputType? keyboardType,
    Widget? trailing,
  }) {
    final isMulti = maxLines > 1;
    return Container(
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.06)
            : Colors.white.withValues(alpha: 0.78),
        borderRadius: AppRadius.radiusSm,
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.14)
              : Colors.black.withValues(alpha: 0.11),
        ),
      ),
      padding: EdgeInsets.symmetric(horizontal: 14, vertical: isMulti ? 10 : 0),
      child: Row(
        crossAxisAlignment: isMulti
            ? CrossAxisAlignment.start
            : CrossAxisAlignment.center,
        children: [
          Expanded(
            child: TextField(
              controller: controller,
              obscureText: obscure,
              maxLines: obscure ? 1 : maxLines,
              keyboardType: keyboardType,
              style: TextStyle(
                fontSize: 13.5,
                fontFamily: mono ? 'Menlo' : null,
                color: scheme.onSurface,
              ),
              decoration: InputDecoration(
                hintText: hint,
                hintStyle: TextStyle(
                  fontSize: 13.5,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.65),
                ),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                disabledBorder: InputBorder.none,
                errorBorder: InputBorder.none,
                focusedErrorBorder: InputBorder.none,
                filled: false,
                isDense: true,
                contentPadding: EdgeInsets.symmetric(
                  vertical: isMulti ? 2 : 10,
                ),
              ),
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 6), trailing],
        ],
      ),
    );
  }

  Widget circleAction({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          customBorder: const RoundedRectangleBorder(
            borderRadius: AppRadius.radiusSm,
          ),
          child: Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              borderRadius: AppRadius.radiusSm,
              color: MacosUiTokens.pillFill(isDark),
              border: Border.all(color: MacosUiTokens.paneBorder(isDark)),
            ),
            child: Icon(icon, size: 15, color: scheme.onSurface),
          ),
        ),
      ),
    );
  }

  Widget flatRow({
    required String label,
    required Widget child,
    bool showDivider = true,
    bool topAlign = false,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final stack = constraints.maxWidth < 420;
        return Container(
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: showDivider
              ? BoxDecoration(
                  border: Border(
                    bottom: BorderSide(color: MacosUiTokens.hairline(isDark)),
                  ),
                )
              : null,
          child: stack
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 6),
                    child,
                  ],
                )
              : Row(
                  crossAxisAlignment: topAlign
                      ? CrossAxisAlignment.start
                      : CrossAxisAlignment.center,
                  children: [
                    SizedBox(
                      width: 112,
                      child: Padding(
                        padding: EdgeInsets.only(top: topAlign ? 8 : 0),
                        child: Text(
                          label,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w400,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(child: child),
                  ],
                ),
        );
      },
    );
  }

  Widget typeChip(_RecordKind k, IconData icon, String label) {
    final selected = state._kind == k;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => state._setState(() => state._kind = k),
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: selected
                ? accent.withValues(alpha: isDark ? 0.14 : 0.08)
                : MacosUiTokens.pillFill(isDark),
            borderRadius: BorderRadius.circular(AppRadius.sm),
            border: Border.all(
              color: selected ? accent : MacosUiTokens.paneBorder(isDark),
              width: selected ? 1.4 : 1.0,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 14,
                color: selected ? accent : scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: selected ? accent : scheme.onSurface,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
