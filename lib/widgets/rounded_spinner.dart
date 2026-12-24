import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../app/tokens.dart';
import 'rounded_orbit_painter.dart';
import 'rounded_progress_ring.dart';

/// The app's progress indicator: a rounded square, like every other control,
/// in place of Material's circle. Takes the same arguments as
/// [CircularProgressIndicator], so it drops in where one was.
///
/// With no [value] a fading stroke runs round the square (busy); with a
/// [value] it fills clockwise from the top (a score, a countdown).
class RoundedSpinner extends StatefulWidget {
  const RoundedSpinner({
    super.key,
    this.value,
    this.strokeWidth = 4,
    this.color,
    this.valueColor,
    this.backgroundColor,
    this.strokeCap,
    this.radius,
  });

  /// 0 to 1, or null while busy.
  final double? value;
  final double strokeWidth;
  final Color? color;
  final Animation<Color?>? valueColor;
  final Color? backgroundColor;

  /// Accepted for drop-in use; the stroke is always round-capped.
  final StrokeCap? strokeCap;

  /// Corner radius; by default it grows with the size, up to the overlay
  /// radius.
  final double? radius;

  @override
  State<RoundedSpinner> createState() => _RoundedSpinnerState();
}

class _RoundedSpinnerState extends State<RoundedSpinner>
    with SingleTickerProviderStateMixin {
  AnimationController? _spin;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(RoundedSpinner old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    if (widget.value == null) {
      _spin ??= AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 1100),
      )..repeat();
    } else {
      _spin?.dispose();
      _spin = null;
    }
  }

  @override
  void dispose() {
    _spin?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color =
        widget.valueColor?.value ??
        widget.color ??
        Theme.of(context).colorScheme.primary;
    return LayoutBuilder(
      builder: (context, constraints) {
        // Like CircularProgressIndicator: fill a tight box, else 36.
        final side = constraints.hasTightWidth && constraints.hasTightHeight
            ? math.min(constraints.maxWidth, constraints.maxHeight)
            : 36.0;
        final radius = widget.radius ?? math.min(AppRadius.lg, side * 0.3);
        final value = widget.value;
        if (value != null) {
          return RoundedProgressRing(
            value: value,
            color: color,
            trackColor: widget.backgroundColor ?? Colors.transparent,
            size: side,
            strokeWidth: widget.strokeWidth,
            radius: radius,
          );
        }
        return Semantics(
          label: 'Loading',
          child: SizedBox.square(
            dimension: side,
            child: AnimatedBuilder(
              animation: _spin!,
              builder: (context, _) => CustomPaint(
                painter: RoundedOrbitPainter(
                  color: color,
                  phase: _spin!.value,
                  radius: radius,
                  trackColor: widget.backgroundColor,
                  strokeWidth: widget.strokeWidth,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
