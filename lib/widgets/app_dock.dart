import 'dart:ui';

import 'package:flutter/material.dart';

import '../app/tokens.dart';

/// An individual navigation target inside [AppDock].
class AppDockItem {
  final IconData icon;
  final IconData activeIcon;
  final String tooltip;
  final bool isSelected;
  final VoidCallback onTap;
  final bool hasBadge;
  final Color? badgeColor;

  const AppDockItem({
    required this.icon,
    required this.activeIcon,
    required this.tooltip,
    required this.isSelected,
    required this.onTap,
    this.hasBadge = false,
    this.badgeColor,
  });
}

/// A floating, fluid translucent frosted glass capsule navigation dock.
///
/// Features:
/// - True visible frosted glass effect (`BackdropFilter(sigma: 22)`) with
///   translucent alpha (`0.35` light / `0.45` dark) so background cards/text
///   visibly refract and blur underneath.
/// - Unclipped dual-layer ambient and depth shadows.
/// - Specular glass highlight border (`1.4px`).
/// - Modern monochrome palette: active tab is solid deep black (light) / white (dark)
///   with NO circular or pill outer container (pure icon only). Inactive tabs are muted slate.
/// - Integrated high-contrast center action button.
class AppDock extends StatelessWidget {
  /// The navigation items to display. If [onCenterAction] or [centerWidget]
  /// is provided, [items] is split into two halves around the center action.
  final List<AppDockItem> items;

  /// Optional tap handler for the center action button (e.g., "Add").
  final VoidCallback? onCenterAction;

  /// Optional tooltip for the center action button.
  final String centerActionTooltip;

  /// Custom center action widget.
  final Widget? centerWidget;

  const AppDock({
    super.key,
    required this.items,
    this.onCenterAction,
    this.centerActionTooltip = 'Add item',
    this.centerWidget,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final hasCenter = onCenterAction != null || centerWidget != null;
    final half = items.length ~/ 2;
    final leftItems = hasCenter ? items.sublist(0, half) : items;
    final rightItems = hasCenter ? items.sublist(half) : <AppDockItem>[];

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      height: 60,
      decoration: BoxDecoration(
        borderRadius: AppRadius.pillAll,
        // Dual-layer unclipped shadows
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.50 : 0.16),
            blurRadius: 28,
            offset: const Offset(0, 10),
            spreadRadius: 0,
          ),
          BoxShadow(
            color: isDark
                ? Colors.white.withValues(alpha: 0.05)
                : Colors.black.withValues(alpha: 0.06),
            blurRadius: 12,
            offset: const Offset(0, 2),
            spreadRadius: -2,
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: AppRadius.pillAll,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: AppRadius.pillAll,
              // Fluid translucent frosted glass background
              color: isDark
                  ? const Color(0xFF14141E).withValues(alpha: 0.45)
                  : Colors.white.withValues(alpha: 0.35),
              border: Border.all(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.22)
                    : Colors.white.withValues(alpha: 0.85),
                width: 1.4,
              ),
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                // Subtle glass specular gradient sheen
                Container(
                  decoration: BoxDecoration(
                    borderRadius: AppRadius.pillAll,
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: isDark
                          ? [
                              Colors.white.withValues(alpha: 0.10),
                              Colors.transparent,
                              Colors.black.withValues(alpha: 0.15),
                            ]
                          : [
                              Colors.white.withValues(alpha: 0.40),
                              Colors.white.withValues(alpha: 0.05),
                            ],
                    ),
                  ),
                ),

                // Navigation items row
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    children: [
                      // Left items
                      for (final item in leftItems)
                        Expanded(child: _DockIconSlot(item: item, isDark: isDark)),

                      // Center Action Button
                      if (hasCenter)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: centerWidget ??
                              _DefaultCenterButton(
                                tooltip: centerActionTooltip,
                                onPressed: onCenterAction!,
                                isDark: isDark,
                              ),
                        ),

                      // Right items
                      for (final item in rightItems)
                        Expanded(child: _DockIconSlot(item: item, isDark: isDark)),
                    ],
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

class _DockIconSlot extends StatelessWidget {
  final AppDockItem item;
  final bool isDark;

  const _DockIconSlot({
    required this.item,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    // Monochrome scheme: active is solid black (light) / white (dark)
    // Inactive is muted slate
    final activeColor = isDark
        ? const Color(0xFFFFFFFF)
        : const Color(0xFF111114);
    final inactiveColor = isDark
        ? const Color(0xFF71717A)
        : const Color(0xFF8E8E93);

    return Center(
      child: Tooltip(
        message: item.tooltip,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: item.onTap,
            borderRadius: AppRadius.pillAll,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: [
                  // Pure icon only: NO outer circle or pill background
                  AnimatedScale(
                    scale: item.isSelected ? 1.10 : 1.0,
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeOutCubic,
                    child: Icon(
                      item.isSelected ? item.activeIcon : item.icon,
                      size: 24,
                      color: item.isSelected ? activeColor : inactiveColor,
                    ),
                  ),

                  // Notification dot badge
                  if (item.hasBadge)
                    Positioned(
                      top: -2,
                      right: -3,
                      child: Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: item.badgeColor ?? const Color(0xFFFF453A),
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DefaultCenterButton extends StatelessWidget {
  final String tooltip;
  final VoidCallback onPressed;
  final bool isDark;

  const _DefaultCenterButton({
    required this.tooltip,
    required this.onPressed,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: const Color(0xFFB46EFA),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFFB46EFA).withValues(alpha: 0.45),
              blurRadius: 14,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onPressed,
            child: const Center(
              child: Icon(
                Icons.add_rounded,
                size: 26,
                color: Colors.white,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
