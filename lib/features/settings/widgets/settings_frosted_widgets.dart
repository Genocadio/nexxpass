import 'dart:io';
import 'dart:ui';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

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
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.08)
              : Colors.black.withValues(alpha: 0.06),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.25 : 0.03),
            blurRadius: 10,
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
        borderRadius: BorderRadius.circular(18),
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
        borderRadius: BorderRadius.circular(12),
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
      child: Text(
        title,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.6,
          color: theme.colorScheme.onSurface.withValues(alpha: 0.60),
        ),
      ),
    );
  }
}

/// Frosted app bar with encircled back navigation button matching record_edit_screen.
PreferredSizeWidget buildFrostedAppBar({
  required BuildContext context,
  required String title,
  List<Widget>? actions,
}) {
  final theme = Theme.of(context);
  final isDark = theme.brightness == Brightness.dark;
  final titleColor = theme.colorScheme.onSurface;

  return AppBar(
    centerTitle: true,
    leadingWidth: 64,
    backgroundColor: Colors.transparent,
    surfaceTintColor: Colors.transparent,
    elevation: 0,
    title: Text(
      title,
      style: TextStyle(
        fontWeight: FontWeight.bold,
        fontSize: 18,
        color: titleColor,
      ),
    ),
    leading: Navigator.of(context).canPop()
        ? Padding(
            padding: const EdgeInsets.only(left: 14),
            child: Center(
              child: Tooltip(
                message: 'Back',
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: isDark
                            ? const Color(0xFF1E1E24).withValues(alpha: 0.85)
                            : Colors.white.withValues(alpha: 0.85),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: isDark
                              ? Colors.white.withValues(alpha: 0.12)
                              : Colors.black.withValues(alpha: 0.08),
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(
                              alpha: isDark ? 0.3 : 0.06,
                            ),
                            blurRadius: 10,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                      child: IconButton(
                        icon: Icon(
                          (theme.platform == TargetPlatform.macOS ||
                                  theme.platform == TargetPlatform.iOS)
                              ? CupertinoIcons.chevron_back
                              : Icons.arrow_back_rounded,
                          size: 20,
                          color: titleColor,
                        ),
                        padding: EdgeInsets.zero,
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          )
        : null,
    actions: actions,
  );
}
