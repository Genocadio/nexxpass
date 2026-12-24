import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../app/tokens.dart';
import '../core/utils/platform_ui.dart';

/// Shared frosted glass card matching [UnlockScreen] so onboarding, vault
/// creation, and unlock screens all share the exact same surface language.
///
/// Uses live [BackdropFilter] on macOS/iOS and a crisp high-alpha surface on
/// Android so animations remain 120fps without GPU framebuffer stalls.
class FrostedAuthCard extends StatelessWidget {
  final Widget child;
  final double maxWidth;
  final EdgeInsetsGeometry padding;
  final Color? borderColor;

  const FrostedAuthCard({
    super.key,
    required this.child,
    this.maxWidth = 420,
    this.padding = const EdgeInsets.fromLTRB(24, 30, 24, 26),
    this.borderColor,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final skipBlur = !kIsWeb && Platform.isAndroid;

    final cardSurface = Container(
      constraints: BoxConstraints(maxWidth: maxWidth),
      padding: padding,
      decoration: BoxDecoration(
        color: isDark
            ? AppPalette.surfaceDark.withValues(alpha: skipBlur ? 0.90 : 0.72)
            : Colors.white.withValues(alpha: skipBlur ? 0.94 : 0.84),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color:
              borderColor ??
              (isDark
                  ? Colors.white.withValues(alpha: 0.12)
                  : Colors.white.withValues(alpha: 0.85)),
          width: 1.0,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.45 : 0.08),
            blurRadius: skipBlur ? 18 : 34,
            offset: const Offset(0, 14),
          ),
          if (!isDark)
            BoxShadow(
              color: AppPalette.inkLight.withValues(alpha: 0.07),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
        ],
      ),
      child: child,
    );

    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: skipBlur
          ? cardSurface
          : BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
              child: cardSurface,
            ),
    );
  }
}

/// Shared ambient radial-glow + geometric dot-grid backdrop used by both the
/// startup splash ([NexxPassBootstrap]) and the unlock screen ([UnlockScreen])
/// so cold launch lands seamlessly on the login canvas.
///
/// Built with lightweight gradients + [CustomPaint] inside a [RepaintBoundary]
/// so it stays 120fps on Android without live GPU framebuffer blurs.
class AmbientAuthBackdrop extends StatelessWidget {
  final bool isDark;

  const AmbientAuthBackdrop({super.key, required this.isDark});

  @override
  Widget build(BuildContext context) {
    final isMacOS =
        !kIsWeb &&
        (isMacOSUi || Theme.of(context).platform == TargetPlatform.macOS);

    if (isMacOS) {
      return RepaintBoundary(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: isDark
                ? const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      AppPalette.canvasDark,
                      AppPalette.canvasDark,
                      AppPalette.canvasDark,
                    ],
                    stops: [0.0, 0.5, 1.0],
                  )
                : const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      AppPalette.canvasLight,
                      AppPalette.canvasLight,
                      AppPalette.canvasLight,
                    ],
                    stops: [0.0, 0.5, 1.0],
                  ),
          ),
        ),
      );
    }

    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Base canvas gradient
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: isDark
                  ? const LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [AppPalette.canvasDark, AppPalette.canvasDark],
                    )
                  : const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [AppPalette.canvasLight, AppPalette.canvasLight],
                    ),
            ),
          ),
          // Soft ambient radial glows
          if (isDark) ...[
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(-0.75, -0.70),
                    radius: 0.95,
                    colors: [
                      AppPalette.inkDark.withValues(alpha: 0.05),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(0.80, 0.75),
                    radius: 0.95,
                    colors: [
                      AppPalette.inkDark.withValues(alpha: 0.03),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ] else ...[
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(0.0, -0.75),
                    radius: 1.05,
                    colors: [
                      AppPalette.inkLight.withValues(alpha: 0.04),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(0.85, 0.85),
                    radius: 0.85,
                    colors: [
                      AppPalette.inkLight.withValues(alpha: 0.05),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ],
          // Very faint geometric dot pattern (~4% opacity) behind the logo/card
          CustomPaint(
            painter: _SubtleDotGridPainter(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.04)
                  : AppPalette.inkLight.withValues(alpha: 0.04),
            ),
          ),
        ],
      ),
    );
  }
}

class _SubtleDotGridPainter extends CustomPainter {
  final Color color;

  const _SubtleDotGridPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    const spacing = 26.0;
    final center = Offset(size.width / 2, size.height * 0.44);
    final maxRadius = math.min(size.width, size.height) * 0.62;
    final paint = Paint()..style = PaintingStyle.fill;

    for (double y = spacing / 2; y < size.height; y += spacing) {
      for (double x = spacing / 2; x < size.width; x += spacing) {
        final dist = (Offset(x, y) - center).distance;
        if (dist > maxRadius) continue;
        final fade = (1.0 - (dist / maxRadius)).clamp(0.0, 1.0);
        paint.color = color.withValues(alpha: color.a * fade * fade);
        canvas.drawCircle(Offset(x, y), 1.15, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _SubtleDotGridPainter oldDelegate) =>
      oldDelegate.color != color;
}
