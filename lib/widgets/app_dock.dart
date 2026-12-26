import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../app/tokens.dart';

// Concentric corners, derived from the sizes: the 44-pt centre button keeps
// the control radius and sits 8 pt inside the 60-pt dock, so the dock's
// corner is 8 + 8 = 16 (the same as the macOS window corner); the 38-pt
// active-tab highlight sits 11 pt in, so its corner is 16 - 11 = 5.
const double _dockHeight = 60;
const double _centerButton = 44;
const double _dockRadius = AppRadius.sm + (_dockHeight - _centerButton) / 2;
const double _tabHighlight = 24 + 6 * 2 + 2; // icon + padding + border
const double _tabRadius = _dockRadius - (_dockHeight - _tabHighlight) / 2;
const BorderRadius _dockCorners = BorderRadius.all(
  Radius.circular(_dockRadius),
);
const BorderRadius _tabCorners = BorderRadius.all(Radius.circular(_tabRadius));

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
/// - Modern monochrome palette: active tab has a subtle rounded-square highlight
///   with solid deep black (light) / white (dark) icon. Inactive tabs are high-contrast slate.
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
    // Live BackdropFilter over scrolling content forces full-screen GPU
    // framebuffer readback every frame on Android. Use a high-opacity frosted
    // tinted surface on Android while preserving live blur on desktop/iOS.
    final skipBlur = !kIsWeb && Platform.isAndroid;

    final hasCenter = onCenterAction != null || centerWidget != null;
    final half = items.length ~/ 2;
    final leftItems = hasCenter ? items.sublist(0, half) : items;
    final rightItems = hasCenter ? items.sublist(half) : <AppDockItem>[];

    final dockSurface = Container(
      decoration: BoxDecoration(
        borderRadius: _dockCorners,
        // Crisp frosted glass background with high contrast in light mode
        color: isDark
            ? AppPalette.surfaceDark.withValues(alpha: skipBlur ? 0.94 : 0.65)
            : Colors.white.withValues(alpha: skipBlur ? 0.96 : 0.92),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.22)
              : Colors.black.withValues(alpha: 0.10),
          width: 1.4,
        ),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          // Subtle glass specular gradient sheen
          Container(
            decoration: BoxDecoration(
              borderRadius: _dockCorners,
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
                        Colors.white.withValues(alpha: 0.60),
                        Colors.white.withValues(alpha: 0.10),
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
                  Expanded(
                    child: _DockIconSlot(item: item, isDark: isDark),
                  ),

                // Center Action Button
                if (hasCenter)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child:
                        centerWidget ??
                        _DefaultCenterButton(
                          tooltip: centerActionTooltip,
                          onPressed: onCenterAction!,
                          isDark: isDark,
                        ),
                  ),

                // Right items
                for (final item in rightItems)
                  Expanded(
                    child: _DockIconSlot(item: item, isDark: isDark),
                  ),
              ],
            ),
          ),
        ],
      ),
    );

    return RepaintBoundary(
      child: Container(
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        height: _dockHeight,
        decoration: BoxDecoration(
          borderRadius: _dockCorners,
          // Dual-layer unclipped shadows with enhanced light mode depth
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.50 : 0.12),
              blurRadius: 28,
              offset: const Offset(0, 10),
              spreadRadius: 0,
            ),
            BoxShadow(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.05)
                  : Colors.black.withValues(alpha: 0.04),
              blurRadius: 12,
              offset: const Offset(0, 2),
              spreadRadius: -2,
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: _dockCorners,
          child: skipBlur
              ? dockSurface
              : BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
                  child: dockSurface,
                ),
        ),
      ),
    );
  }
}

class _DockIconSlot extends StatelessWidget {
  final AppDockItem item;
  final bool isDark;

  const _DockIconSlot({required this.item, required this.isDark});

  @override
  Widget build(BuildContext context) {
    // High-contrast scheme: active is solid black (light) / white (dark) with a rounded-square bg
    // Inactive is crisp slate-600 (light) / zinc-400 (dark) for full WCAG AA contrast
    final activeColor = isDark
        ? const Color(0xFFFFFFFF)
        : const Color(0xFF111114);
    final inactiveColor = isDark ? Color(0xFF9A9AA0) : Color(0xFF55555B);

    return Center(
      child: Tooltip(
        message: item.tooltip,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: item.onTap,
            borderRadius: _tabCorners,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                borderRadius: _tabCorners,
                color: item.isSelected
                    ? (isDark
                          ? Colors.white.withValues(alpha: 0.14)
                          : const Color(0xFF111114).withValues(alpha: 0.09))
                    : Colors.transparent,
                border: Border.all(
                  color: item.isSelected
                      ? (isDark
                            ? Colors.white.withValues(alpha: 0.20)
                            : Colors.black.withValues(alpha: 0.10))
                      : Colors.transparent,
                  width: 1.0,
                ),
              ),
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: [
                  AnimatedScale(
                    scale: item.isSelected ? 1.05 : 1.0,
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
                          color: item.badgeColor ?? AppPalette.redLight,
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
        width: _centerButton,
        height: _centerButton,
        decoration: BoxDecoration(
          borderRadius: AppRadius.radiusSm,
          color: Theme.of(context).colorScheme.primary,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.4 : 0.18),
              blurRadius: 14,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            customBorder: const RoundedRectangleBorder(
              borderRadius: AppRadius.radiusSm,
            ),
            onTap: onPressed,
            child: Center(
              child: Icon(
                Icons.add_rounded,
                size: 26,
                color: Theme.of(context).colorScheme.onPrimary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
