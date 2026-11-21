import 'package:material_ui/material_ui.dart';

/// App-wide brand logo widget for NexxPass.
///
/// Features the custom padlock monogram letter "N".
/// In dark mode, it automatically defaults to solid white ([Colors.white]).
/// In light mode, it automatically defaults to deep obsidian black ([Color(0xFF111114)]).
/// An explicit [color] override can be passed if a tinted version is needed.
class AppLogo extends StatelessWidget {
  /// The width and height of the logo square.
  final double size;

  /// Optional color override. When null, defaults to white in dark mode
  /// and obsidian black (`#111114`) in light mode.
  final Color? color;

  /// Whether to display the logo inside a frosted / rounded container.
  final bool withContainer;

  /// Custom container background color (when [withContainer] is true).
  final Color? containerColor;

  /// Custom container border radius (when [withContainer] is true).
  final double? borderRadius;

  const AppLogo({
    super.key,
    this.size = 64,
    this.color,
    this.withContainer = false,
    this.containerColor,
    this.borderRadius,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final effectiveColor = color ?? (isDark ? Colors.white : const Color(0xFF111114));

    final logoImage = Image.asset(
      'assets/images/logo.png',
      width: size,
      height: size,
      color: effectiveColor,
      fit: BoxFit.contain,
      errorBuilder: (context, error, stackTrace) {
        // Fallback icon in case assets are unavailable during bare-widget unit tests
        return Icon(
          Icons.lock_rounded,
          size: size,
          color: effectiveColor,
        );
      },
    );

    if (!withContainer) {
      return logoImage;
    }

    final effectiveRadius = borderRadius ?? (size * 0.28);
    final effectiveBg = containerColor ??
        (isDark
            ? Colors.white.withValues(alpha: 0.10)
            : const Color(0xFF111114).withValues(alpha: 0.08));

    return Container(
      width: size * 1.4,
      height: size * 1.4,
      decoration: BoxDecoration(
        color: effectiveBg,
        borderRadius: BorderRadius.circular(effectiveRadius),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.14)
              : Colors.black.withValues(alpha: 0.08),
          width: 1.2,
        ),
      ),
      child: Center(child: logoImage),
    );
  }
}
