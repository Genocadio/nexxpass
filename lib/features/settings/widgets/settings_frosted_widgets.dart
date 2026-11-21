import 'dart:io';
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../../widgets/floating_pill_header.dart';
export '../../../widgets/floating_pill_header.dart' show floatingHeaderTopOffset;

/// A frosted glass card container for settings sections and items.
class FrostedSettingsCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry margin;

  const FrostedSettingsCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
    this.margin = const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final skipBlur = !kIsWeb && Platform.isAndroid;
    final card = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: isDark
            ? const Color(0xFF16161B).withValues(alpha: skipBlur ? 0.94 : 0.75)
            : Colors.white.withValues(alpha: skipBlur ? 0.96 : 0.85),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.08)
              : Colors.black.withValues(alpha: 0.06),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.25 : 0.03),
            blurRadius: skipBlur ? 4 : 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: child,
      ),
    );

    return Container(
      margin: margin,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(22),
        child: skipBlur
            ? card
            : BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                child: card,
              ),
      ),
    );
  }
}

/// A squircle icon badge with a subtle frosted aura and toned background.
class SettingsIconBadge extends StatelessWidget {
  final IconData icon;
  final Color? color;
  final double size;

  const SettingsIconBadge({
    super.key,
    required this.icon,
    this.color,
    this.size = 20,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final iconColor = color ?? theme.colorScheme.primary;
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: iconColor.withValues(alpha: 0.10),
        shape: BoxShape.circle,
        border: Border.all(
          color: iconColor.withValues(alpha: 0.12),
          width: 1,
        ),
      ),
      child: Center(
        child: Icon(icon, size: size, color: iconColor),
      ),
    );
  }
}

/// Section header label above frosted cards.
class SettingsSectionHeader extends StatelessWidget {
  final String title;
  const SettingsSectionHeader({super.key, required this.title});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
      child: Center(
        child: Text(
          title,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.6,
            color: theme.colorScheme.onSurface.withValues(alpha: 0.60),
          ),
        ),
      ),
    );
  }
}

/// Floating pill app bar with a round frosted back button matching the
/// main board's infinity-UI header.
PreferredSizeWidget buildFrostedAppBar({
  required BuildContext context,
  required String title,
  List<Widget>? actions,
}) {
  return FloatingPillAppBar(
    title: title,
    actions: actions,
  );
}
