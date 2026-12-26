import 'dart:ui';

import 'package:material_ui/material_ui.dart';

/// A busy indicator for the app's rounded-square seals (unlock, first
/// sync): a fading stroke that runs round a rounded square rather than a
/// circle spinning, so it follows the shape it surrounds.
///
/// Drive [phase] from 0 to 1 with a repeating controller.
class RoundedOrbitPainter extends CustomPainter {
  final Color color;

  /// Drawn under the stroke, the whole way round (null: none).
  final Color? trackColor;

  /// 0 to 1: where the head of the stroke is on its way round.
  final double phase;
  final double radius;

  const RoundedOrbitPainter({
    required this.color,
    required this.phase,
    required this.radius,
    this.trackColor,
    this.strokeWidth = 2.4,
  });

  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = strokeWidth;
    final rect = (Offset.zero & size).deflate(stroke / 2);
    final track = Path()
      ..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)));
    final metric = track.computeMetrics().first;
    if (trackColor != null) {
      canvas.drawPath(
        track,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..color = trackColor!,
      );
    }
    final total = metric.length;
    // A tail a third of the way round, fading towards its end.
    final tail = total * 0.34;
    final head = phase * total;
    const pieces = 12;
    for (var i = 0; i < pieces; i++) {
      final from = head - tail * (i + 1) / pieces;
      final to = head - tail * i / pieces;
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round
        ..color = color.withValues(alpha: 1 - i / pieces);
      _drawSpan(canvas, metric, total, from, to, paint);
    }
  }

  /// Draws [from]..[to] along the outline, wrapping past the start.
  static void _drawSpan(
    Canvas canvas,
    PathMetric metric,
    double total,
    double from,
    double to,
    Paint paint,
  ) {
    var a = from % total;
    var b = to % total;
    if (a < 0) a += total;
    if (b < 0) b += total;
    if (a <= b) {
      canvas.drawPath(metric.extractPath(a, b), paint);
    } else {
      canvas.drawPath(metric.extractPath(a, total), paint);
      canvas.drawPath(metric.extractPath(0, b), paint);
    }
  }

  @override
  bool shouldRepaint(covariant RoundedOrbitPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.trackColor != trackColor ||
      oldDelegate.phase != phase ||
      oldDelegate.radius != radius ||
      oldDelegate.strokeWidth != strokeWidth;
}
