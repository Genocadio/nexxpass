import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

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
                      colors: [Color(0xFF0B0C12), Color(0xFF0F111A)],
                    )
                  : const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0xFFF7F8FC), Color(0xFFEEF1F7)],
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
                      const Color(0xFF4F46E5).withValues(alpha: 0.16),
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
                      const Color(0xFF7C3AED).withValues(alpha: 0.12),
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
                      const Color(0xFF93C5FD).withValues(alpha: 0.24),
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
                      const Color(0xFFCBD5E1).withValues(alpha: 0.30),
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
                  : const Color(0xFF334155).withValues(alpha: 0.04),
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
