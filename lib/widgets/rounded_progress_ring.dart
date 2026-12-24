import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../app/tokens.dart';

/// A countdown drawn around a rounded square, the app's control shape,
/// instead of a circle.
///
/// The stroke starts at the top centre and runs clockwise, like a clock
/// hand, shrinking as [value] falls from 1 to 0.
class RoundedProgressRing extends StatelessWidget {
  const RoundedProgressRing({
    super.key,
    required this.value,
    required this.color,
    required this.trackColor,
    this.size = 20,
    this.strokeWidth = 2,
    this.radius = AppRadius.xs,
    this.child,
  });

  /// Remaining fraction, 0 to 1.
  final double value;
  final Color color;
  final Color trackColor;
  final double size;
  final double strokeWidth;
  final double radius;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _RingPainter(
          value: value.clamp(0.0, 1.0),
          color: color,
          trackColor: trackColor,
          strokeWidth: strokeWidth,
          radius: radius,
        ),
        child: child == null ? null : Center(child: child),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter({
    required this.value,
    required this.color,
    required this.trackColor,
    required this.strokeWidth,
    required this.radius,
  });

  final double value;
  final Color color;
  final Color trackColor;
  final double strokeWidth;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final inset = strokeWidth / 2;
    final rect = Rect.fromLTWH(
      inset,
      inset,
      size.width - strokeWidth,
      size.height - strokeWidth,
    );
    final r = Radius.circular(radius);
    // Start at the top centre so the sweep reads like a clock.
    final path = Path()
      ..moveTo(rect.center.dx, rect.top)
      ..lineTo(rect.right - r.x, rect.top)
      ..arcToPoint(Offset(rect.right, rect.top + r.y), radius: r)
      ..lineTo(rect.right, rect.bottom - r.y)
      ..arcToPoint(Offset(rect.right - r.x, rect.bottom), radius: r)
      ..lineTo(rect.left + r.x, rect.bottom)
      ..arcToPoint(Offset(rect.left, rect.bottom - r.y), radius: r)
      ..lineTo(rect.left, rect.top + r.y)
      ..arcToPoint(Offset(rect.left + r.x, rect.top), radius: r)
      ..close();
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(path, stroke..color = trackColor);
    if (value <= 0) return;
    final ui.PathMetric metric = path.computeMetrics().first;
    canvas.drawPath(
      metric.extractPath(0, metric.length * value),
      stroke..color = color,
    );
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.value != value ||
      old.color != color ||
      old.trackColor != trackColor ||
      old.strokeWidth != strokeWidth ||
      old.radius != radius;
}
