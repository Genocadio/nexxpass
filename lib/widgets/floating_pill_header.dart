import 'dart:io';
import 'dart:ui';

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../app/tokens.dart';

/// Standard top scroll offset so content starts cleanly below a
/// [FloatingPillHeader] while scrolling continuously underneath it ("infinity UI").
double floatingHeaderTopOffset(BuildContext context) =>
    MediaQuery.paddingOf(context).top + 68.0;

/// Floating circular frosted-glass icon button (44x44) matching the vault list
/// header and record detail screen.
class FloatingGlassIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final Color? iconColor;

  const FloatingGlassIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.iconColor,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final skipBlur = !kIsWeb && Platform.isAndroid;
    final btn = Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: isDark
            ? const Color(0xFF181824).withValues(alpha: skipBlur ? 0.94 : 0.82)
            : Colors.white.withValues(alpha: skipBlur ? 0.96 : 0.90),
        borderRadius: BorderRadius.circular(22),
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
        child: IconButton(
          icon: Icon(icon, size: 20),
          color: iconColor ?? (isDark ? Colors.white : AppColors.mainBlack),
          tooltip: tooltip,
          padding: EdgeInsets.zero,
          onPressed: onTap,
        ),
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(22),
      child: skipBlur
          ? btn
          : BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
              child: btn,
            ),
    );
  }
}

/// Floating centered frosted-glass title pill (height 44, radius 22) matching
/// the main board's floating pill language.
class FloatingHeaderPill extends StatelessWidget {
  final String title;
  final IconData? icon;
  final Color? iconColor;

  const FloatingHeaderPill({
    super.key,
    required this.title,
    this.icon,
    this.iconColor,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final skipBlur = !kIsWeb && Platform.isAndroid;
    final textColor = isDark ? Colors.white : AppColors.mainBlack;

    final pill = Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      decoration: BoxDecoration(
        color: isDark
            ? const Color(0xFF181824).withValues(alpha: skipBlur ? 0.94 : 0.82)
            : Colors.white.withValues(alpha: skipBlur ? 0.96 : 0.90),
        borderRadius: BorderRadius.circular(22),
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
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 17, color: iconColor ?? theme.colorScheme.primary),
            const SizedBox(width: 8),
          ],
          Flexible(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 15,
                letterSpacing: -0.1,
                color: textColor,
              ),
            ),
          ),
        ],
      ),
    );

    return ClipRRect(
      borderRadius: BorderRadius.circular(22),
      child: skipBlur
          ? pill
          : BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
              child: pill,
            ),
    );
  }
}

/// Floating infinity-UI header bar: optional round back button on the left,
/// centered frosted title pill, and optional trailing widget(s) on the right.
///
/// Designed to float over a `Positioned.fill` scrollable body inside a `Stack`
/// (or inside a `Scaffold` with `extendBodyBehindAppBar: true`).
class FloatingPillHeader extends StatelessWidget {
  final String title;
  final IconData? icon;
  final Color? iconColor;
  final bool showBackButton;
  final VoidCallback? onBack;
  final String backTooltip;
  final Widget? trailing;

  const FloatingPillHeader({
    super.key,
    required this.title,
    this.icon,
    this.iconColor,
    this.showBackButton = false,
    this.onBack,
    this.backTooltip = 'Back',
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final platform = Theme.of(context).platform;
    final backIcon =
        (platform == TargetPlatform.macOS || platform == TargetPlatform.iOS)
        ? CupertinoIcons.chevron_back
        : Icons.arrow_back_rounded;

    final leftWidget = showBackButton
        ? FloatingGlassIconButton(
            icon: backIcon,
            tooltip: backTooltip,
            onTap: onBack ?? () => Navigator.of(context).maybePop(),
          )
        : (trailing != null ? const SizedBox(width: 44) : null);

    final rightWidget =
        trailing ?? (showBackButton ? const SizedBox(width: 44) : null);

    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Row(
          children: [
            if (leftWidget != null) ...[
              leftWidget,
              const SizedBox(width: 8),
            ],
            Expanded(
              child: Center(
                child: FloatingHeaderPill(
                  title: title,
                  icon: icon,
                  iconColor: iconColor,
                ),
              ),
            ),
            if (rightWidget != null) ...[
              const SizedBox(width: 8),
              rightWidget,
            ],
          ],
        ),
      ),
    );
  }
}

/// A transparent [PreferredSizeWidget] hosting [FloatingPillHeader] so any
/// `Scaffold(extendBodyBehindAppBar: true)` gets the same floating pill &
/// round back button without a rectangular AppBar.
class FloatingPillAppBar extends StatelessWidget
    implements PreferredSizeWidget {
  final String title;
  final IconData? icon;
  final Color? iconColor;
  final bool? showBackButton;
  final VoidCallback? onBack;
  final List<Widget>? actions;

  const FloatingPillAppBar({
    super.key,
    required this.title,
    this.icon,
    this.iconColor,
    this.showBackButton,
    this.onBack,
    this.actions,
  });

  @override
  Size get preferredSize => const Size.fromHeight(60);

  @override
  Widget build(BuildContext context) {
    final canPop = showBackButton ?? Navigator.of(context).canPop();
    Widget? trailing;
    if (actions != null && actions!.isNotEmpty) {
      trailing = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (int i = 0; i < actions!.length; i++) ...[
            if (i > 0) const SizedBox(width: 6),
            actions![i],
          ],
        ],
      );
    }

    return FloatingPillHeader(
      title: title,
      icon: icon,
      iconColor: iconColor,
      showBackButton: canPop,
      onBack: onBack,
      trailing: trailing,
    );
  }
}
