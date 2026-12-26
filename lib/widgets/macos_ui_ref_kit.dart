import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app/tokens.dart';

/// Shared macOS desktop UI primitives aligned with the Vaultly `ui_ref`
/// Liquid Glass design system (supports both Light and Dark themes).
class MacosUiTokens {
  MacosUiTokens._();

  /// Window corner, pane inset and pane corner: see [AppRadius].
  static const double windowCornerRadius = AppRadius.windowCorner;
  static const double windowInset = AppRadius.windowInset;
  static const double paneRadius = AppRadius.md;

  // Same values as AppPalette (lib/app/tokens.dart) and the browser
  // extension: neutral surfaces, ink, and the brand as the only accent.
  static const Color accentLight = AppPalette.inkLight;
  static const Color accentDark = AppPalette.inkDark;

  /// The accent the user picked (Settings › General › Accent color), from
  /// the theme. With the default NexxPass accent this is [accentLight] or
  /// [accentDark], the brand ink.
  static Color accentOf(BuildContext context) =>
      Theme.of(context).colorScheme.primary;

  /// Text or icon colour on an [accentOf] background: readable on any
  /// accent, the brand's own on the default.
  static Color onAccentOf(BuildContext context) =>
      Theme.of(context).colorScheme.onPrimary;

  /// Flat neutral canvas (kept as a gradient for existing callers).
  static LinearGradient windowBackdropGradient(bool isDark) => LinearGradient(
    colors: [AppPalette.canvas(isDark), AppPalette.canvas(isDark)],
  );

  static Color paneSurface(bool isDark) => isDark
      ? AppPalette.surfaceDark.withValues(alpha: 0.92)
      : Colors.white.withValues(alpha: 0.92);

  static Color detailSurface(bool isDark) => isDark
      ? AppPalette.surfaceDark.withValues(alpha: 0.96)
      : Colors.white.withValues(alpha: 0.96);

  static Color sidebarSurface(bool isDark) => isDark
      ? AppPalette.canvasDark.withValues(alpha: 0.9)
      : AppPalette.canvasLight.withValues(alpha: 0.9);

  static Color paneBorder(bool isDark) => AppPalette.border(isDark);

  static Color hairline(bool isDark) => isDark
      ? Colors.white.withValues(alpha: 0.08)
      : AppPalette.inkLight.withValues(alpha: 0.06);

  static Color canvasBackground(bool isDark) => AppPalette.canvas(isDark);

  static Color pillFill(bool isDark) => AppPalette.subtle(isDark);

  /// Tint behind a selected row or pill, from the chosen accent.
  static Color selectedPillFillOf(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return accentOf(context).withValues(alpha: isDark ? 0.14 : 0.08);
  }

  // State colours. Purple and teal are neutral now: a chart still tells
  // five categories apart (red, amber, ink, grey, green) without new hues.
  static Color statusRed(bool isDark) => AppPalette.red(isDark);
  static Color statusAmber(bool isDark) => AppPalette.amber(isDark);
  static Color statusPurple(bool isDark) => AppPalette.ink(isDark);
  static Color statusTeal(bool isDark) => AppColors.recordNeutral;
  static Color statusGreen(bool isDark) => AppPalette.green(isDark);
}

/// 3-segment top progress bar matching `Setup 1/2/3 · ui_ref`.
class MacosStepProgressBar extends StatelessWidget {
  final int currentStep; // 1-based
  final int totalSteps;

  const MacosStepProgressBar({
    super.key,
    required this.currentStep,
    this.totalSteps = 3,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final activeColor = MacosUiTokens.accentOf(context);
    final trackColor = isDark
        ? Colors.white.withValues(alpha: 0.12)
        : Colors.black.withValues(alpha: 0.10);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            for (var i = 1; i <= totalSteps; i++) ...[
              if (i > 1) const SizedBox(width: 8),
              Expanded(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 220),
                  height: 3.5,
                  decoration: BoxDecoration(
                    color: i <= currentStep ? activeColor : trackColor,
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                  ),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 12),
        Text(
          'Step $currentStep of $totalSteps',
          style: theme.textTheme.labelSmall?.copyWith(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

/// Radio-style selectable option card matching `Setup 1 · Start.png`.
class MacosSelectionCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;

  const MacosSelectionCard({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final accent = MacosUiTokens.accentOf(context);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            color: selected
                ? accent.withValues(alpha: isDark ? 0.16 : 0.09)
                : (isDark
                      ? Colors.white.withValues(alpha: 0.04)
                      : Colors.white.withValues(alpha: 0.85)),
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(
              color: selected
                  ? accent
                  : (isDark
                        ? Colors.white.withValues(alpha: 0.10)
                        : Colors.black.withValues(alpha: 0.08)),
              width: selected ? 1.5 : 1.0,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  borderRadius: AppRadius.radiusSm,
                  color: selected
                      ? accent
                      : (isDark
                            ? Colors.white.withValues(alpha: 0.14)
                            : const Color(0xFF5F6368)),
                ),
                child: Icon(
                  icon,
                  color: selected
                      ? MacosUiTokens.onAccentOf(context)
                      : Colors.white,
                  size: 20,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        fontSize: 14.5,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Container(
                width: 20,
                height: 20,
                decoration: BoxDecoration(
                  borderRadius: AppRadius.radiusXs,
                  border: Border.all(
                    color: selected
                        ? accent
                        : (isDark
                              ? Colors.white.withValues(alpha: 0.30)
                              : Colors.black.withValues(alpha: 0.25)),
                    width: selected ? 6 : 1.5,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 5-segment horizontal strength meter matching `Setup 2 · Create account.png`.
class MacosStrengthSegments extends StatelessWidget {
  final int score; // 0..4
  final String? crackTime;
  final bool compact;

  const MacosStrengthSegments({
    super.key,
    required this.score,
    this.crackTime,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final idx = score.clamp(0, 4);
    const labels = ['Very weak', 'Weak', 'Fair', 'Strong', 'Very strong'];
    const colors = [
      AppPalette.redLight,
      Color(0xFFEA580C),
      AppPalette.amberLight,
      Color(0xFF65A30D),
      AppPalette.greenLight,
    ];
    final activeColor = colors[idx];
    final filledCount = idx + 1;
    final emptyColor = isDark
        ? Colors.white.withValues(alpha: 0.12)
        : Colors.black.withValues(alpha: 0.10);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            for (var i = 0; i < 5; i++) ...[
              if (i > 0) SizedBox(width: compact ? 3 : 6),
              Expanded(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  height: 4,
                  decoration: BoxDecoration(
                    color: i < filledCount ? activeColor : emptyColor,
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                  ),
                ),
              ),
            ],
          ],
        ),
        if (!compact) ...[
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                labels[idx],
                style: theme.textTheme.labelSmall?.copyWith(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: activeColor,
                ),
              ),
              if (crackTime != null && crackTime!.isNotEmpty)
                Text(
                  'Crack time: $crackTime',
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontSize: 11.5,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

/// Floating rounded desktop pane matching the 3-pane macOS window in `Vault.png`.
class MacosFloatingPane extends StatelessWidget {
  final Widget child;
  final bool isSidebar;
  final double borderRadius;
  final EdgeInsetsGeometry? padding;

  const MacosFloatingPane({
    super.key,
    required this.child,
    this.isSidebar = false,
    this.borderRadius = MacosUiTokens.paneRadius,
    this.padding,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final skipBlur = !kIsWeb && Platform.isAndroid;
    final surface = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: isSidebar
            ? MacosUiTokens.sidebarSurface(isDark)
            : MacosUiTokens.paneSurface(isDark),
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(color: MacosUiTokens.paneBorder(isDark), width: 1.0),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.30 : 0.06),
            blurRadius: 24,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: child,
    );

    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: skipBlur
          ? surface
          : BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
              child: surface,
            ),
    );
  }
}

/// Frosted 28px settings group card matching `General.dc.html`, `Security.dc.html`,
/// `Autofill.dc.html`, and `Browsers.dc.html` (`.c { border-radius: 28px; padding: 4px 20px; }`).
class MacosSettingsCard extends StatelessWidget {
  final List<Widget> children;
  final EdgeInsetsGeometry padding;

  const MacosSettingsCard({
    super.key,
    required this.children,
    this.padding = const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: isDark
            ? AppPalette.surfaceDark.withValues(alpha: 0.68)
            : Colors.white.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: MacosUiTokens.paneBorder(isDark)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.24 : 0.06),
            blurRadius: 24,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: children,
      ),
    );
  }
}

/// Flat settings row inside [MacosSettingsCard] matching `.f` in `ui_ref`.
class MacosSettingsRow extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget? leading;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool isLast;

  const MacosSettingsRow({
    super.key,
    required this.title,
    this.subtitle,
    this.leading,
    this.trailing,
    this.onTap,
    this.isLast = false,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final row = LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < 460 && trailing != null;
        return Container(
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
            border: isLast
                ? null
                : Border(
                    bottom: BorderSide(color: MacosUiTokens.hairline(isDark)),
                  ),
          ),
          child: narrow
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        if (leading != null) ...[
                          leading!,
                          const SizedBox(width: 12),
                        ],
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                title,
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w500,
                                  color: scheme.onSurface,
                                ),
                              ),
                              if (subtitle != null && subtitle!.isNotEmpty)
                                Text(
                                  subtitle!,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Align(alignment: Alignment.centerRight, child: trailing!),
                  ],
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    if (leading != null) ...[
                      leading!,
                      const SizedBox(width: 12),
                    ],
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            title,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                              color: scheme.onSurface,
                            ),
                          ),
                          if (subtitle != null && subtitle!.isNotEmpty)
                            Text(
                              subtitle!,
                              style: TextStyle(
                                fontSize: 12,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (trailing != null) ...[
                      const SizedBox(width: 12),
                      Flexible(flex: 0, child: trailing!),
                    ],
                  ],
                ),
        );
      },
    );

    if (onTap == null) return row;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: row,
      ),
    );
  }
}

/// Bold 13px section heading above a [MacosSettingsCard].
class MacosSectionLabel extends StatelessWidget {
  final String text;
  final Widget? trailing;

  const MacosSectionLabel(this.text, {super.key, this.trailing});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// Pill choice chip matching `.ch` / `.ch.on` in `ui_ref`.
class MacosChoiceChip extends StatelessWidget {
  final String label;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  const MacosChoiceChip({
    super.key,
    required this.label,
    required this.selected,
    this.enabled = true,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = MacosUiTokens.accentOf(context);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
          decoration: BoxDecoration(
            color: selected
                ? MacosUiTokens.selectedPillFillOf(context)
                : MacosUiTokens.pillFill(isDark),
            borderRadius: BorderRadius.circular(AppRadius.sm),
            border: Border.all(
              color: selected
                  ? accent
                  : (isDark
                        ? Colors.white.withValues(alpha: 0.14)
                        : Colors.black.withValues(alpha: 0.12)),
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: !enabled
                  ? scheme.onSurfaceVariant.withValues(alpha: 0.45)
                  : (selected ? accent : scheme.onSurface),
            ),
          ),
        ),
      ),
    );
  }
}

/// Glass pill button matching `.s` / primary capsule actions in `ui_ref`.
class MacosGlassPillButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final EdgeInsetsGeometry padding;
  final bool primary;

  const MacosGlassPillButton({
    super.key,
    required this.label,
    this.icon,
    required this.onPressed,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
    this.primary = false,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = MacosUiTokens.accentOf(context);
    final isDisabled = onPressed == null;
    final foreground = primary
        ? Colors.white.withValues(alpha: isDisabled ? 0.6 : 1.0)
        : (isDisabled
              ? scheme.onSurfaceVariant.withValues(alpha: 0.5)
              : scheme.onSurface);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            color: primary
                ? accent.withValues(alpha: isDisabled ? 0.45 : 1.0)
                : MacosUiTokens.pillFill(isDark),
            borderRadius: BorderRadius.circular(AppRadius.sm),
            border: primary
                ? null
                : Border.all(color: MacosUiTokens.paneBorder(isDark)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 14, color: foreground),
                const SizedBox(width: 6),
              ],
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: primary ? FontWeight.w600 : FontWeight.w500,
                    color: foreground,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Blue pill tag matching `.tag` in `ui_ref` (e.g. `Every 7 days`, `Keep both`).
class MacosSettingsTag extends StatelessWidget {
  final String label;
  final VoidCallback? onTap;

  const MacosSettingsTag({super.key, required this.label, this.onTap});

  @override
  Widget build(BuildContext context) {
    final accent = MacosUiTokens.accentOf(context);
    final pill = Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: MacosUiTokens.selectedPillFillOf(context),
        borderRadius: BorderRadius.circular(AppRadius.sm),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: accent,
        ),
      ),
    );
    if (onTap == null) return pill;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: pill,
      ),
    );
  }
}

/// True macOS capsule/pill search bar (immune to global InputDecorationTheme
/// rectangular fills or borders).
class MacosSearchPill extends StatelessWidget {
  final TextEditingController controller;
  final FocusNode focusNode;
  final String hintText;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;

  const MacosSearchPill({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.onChanged,
    required this.onClear,
    this.hintText = 'Search',
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final accent = MacosUiTokens.accentOf(context);

    return ListenableBuilder(
      listenable: Listenable.merge([focusNode, controller]),
      builder: (context, _) {
        final focused = focusNode.hasFocus;
        final hasText = controller.text.isNotEmpty;
        return ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.sm),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            curve: Curves.easeOutCubic,
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: focused
                  ? (isDark
                        ? AppPalette.surfaceDark.withValues(alpha: 0.92)
                        : Colors.white.withValues(alpha: 0.94))
                  : MacosUiTokens.pillFill(isDark),
              borderRadius: BorderRadius.circular(AppRadius.sm),
              border: Border.all(
                color: focused
                    ? accent.withValues(alpha: 0.85)
                    : (isDark
                          ? Colors.white.withValues(alpha: 0.14)
                          : Colors.black.withValues(alpha: 0.10)),
                width: focused ? 1.5 : 1.0,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.search_rounded,
                  size: 16,
                  color: focused
                      ? accent
                      : scheme.onSurfaceVariant.withValues(alpha: 0.82),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: TextField(
                    controller: controller,
                    focusNode: focusNode,
                    onChanged: onChanged,
                    cursorColor: accent,
                    style: TextStyle(fontSize: 13, color: scheme.onSurface),
                    decoration: InputDecoration(
                      hintText: hintText,
                      hintStyle: TextStyle(
                        fontSize: 13,
                        color: scheme.onSurfaceVariant,
                      ),
                      filled: false,
                      fillColor: Colors.transparent,
                      isDense: true,
                      isCollapsed: true,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      disabledBorder: InputBorder.none,
                      errorBorder: InputBorder.none,
                      focusedErrorBorder: InputBorder.none,
                      contentPadding: const EdgeInsets.symmetric(vertical: 8),
                    ),
                  ),
                ),
                if (hasText) ...[
                  const SizedBox(width: 4),
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onClear,
                    child: Icon(
                      Icons.cancel_rounded,
                      size: 15,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.72),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Reusable Liquid Glass modal dialog shell with rounded 28px corners,
/// backdrop blur, hairline specular border, Escape-to-dismiss, and consistent
/// header + action bar layout for Light & Dark modes.
class MacosGlassDialog extends StatelessWidget {
  final String title;
  final String? subtitle;
  final IconData? icon;
  final Color? iconColor;
  final Widget child;
  final List<Widget> actions;
  final double maxWidth;
  final bool dismissibleWithEscape;
  final VoidCallback? onEscape;

  const MacosGlassDialog({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.iconColor,
    required this.child,
    this.actions = const [],
    this.maxWidth = 420,
    this.dismissibleWithEscape = true,
    this.onEscape,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final accent = iconColor ?? MacosUiTokens.accentOf(context);

    Widget dialogCard = Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.lg),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
            child: Container(
              decoration: BoxDecoration(
                color: isDark
                    ? AppPalette.surfaceDark.withValues(alpha: 0.94)
                    : Colors.white.withValues(alpha: 0.95),
                borderRadius: BorderRadius.circular(AppRadius.lg),
                border: Border.all(
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.14)
                      : Colors.black.withValues(alpha: 0.08),
                  width: 1.0,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: isDark ? 0.48 : 0.16),
                    blurRadius: 36,
                    offset: const Offset(0, 14),
                  ),
                ],
              ),
              padding: const EdgeInsets.fromLTRB(24, 22, 24, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      if (icon != null) ...[
                        Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            borderRadius: AppRadius.radiusSm,
                            color: accent.withValues(
                              alpha: isDark ? 0.22 : 0.12,
                            ),
                            border: Border.all(
                              color: accent.withValues(
                                alpha: isDark ? 0.35 : 0.22,
                              ),
                            ),
                          ),
                          child: Icon(icon, size: 19, color: accent),
                        ),
                        const SizedBox(width: 12),
                      ],
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              title,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                                fontSize: 17.5,
                                letterSpacing: -0.25,
                                color: scheme.onSurface,
                              ),
                            ),
                            if (subtitle != null && subtitle!.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                subtitle!,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  fontSize: 12.5,
                                  color: scheme.onSurfaceVariant,
                                  height: 1.3,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  Flexible(child: SingleChildScrollView(child: child)),
                  if (actions.isNotEmpty) ...[
                    const SizedBox(height: 20),
                    // Wraps rather than overflowing when the dialog is
                    // narrow (a phone, or long button labels).
                    Wrap(
                      alignment: WrapAlignment.end,
                      spacing: 8,
                      runSpacing: 8,
                      children: actions,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );

    if (!dismissibleWithEscape) return dialogCard;

    return Focus(
      autofocus: true,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          if (onEscape != null) {
            onEscape!();
          } else {
            Navigator.of(context).maybePop();
          }
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: dialogCard,
    );
  }
}
