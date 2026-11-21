import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Release-safe performance and frame-timing instrumentation (`P0-1`).
///
/// Enable in release or profile builds with:
/// `--dart-define=NEXXPASS_PERF_LOGS=true`
///
/// Never pass vault content, record titles, usernames, URLs, or secrets into
/// [perfLog] — only operation names, counts, and elapsed milliseconds.
const bool kPerfLogsEnabled =
    kDebugMode || bool.fromEnvironment('NEXXPASS_PERF_LOGS');

/// Emits a performance log line when [kPerfLogsEnabled] is true, even in
/// profile/release builds where [debugPrint] is suppressed by `main()`.
void perfLog(String message) {
  if (!kPerfLogsEnabled) return;
  // `debugPrintSynchronously` bypasses any `debugPrint = ...` override in
  // `main()` and writes directly to `stdout` / Android `logcat` (`I/flutter`).
  debugPrintSynchronously('[Perf] $message');
}

bool _jankObserverRegistered = false;

/// Registers a `SchedulerBinding.addTimingsCallback` observer when
/// `--dart-define=NEXXPASS_PERF_LOGS=true` (or profile mode with flag) is set,
/// reporting frames whose build or raster duration exceeds 16.7 ms (60 fps).
void initJankInstrumentation() {
  if (_jankObserverRegistered) return;
  if (!const bool.fromEnvironment('NEXXPASS_PERF_LOGS')) return;
  _jankObserverRegistered = true;

  const frameBudgetMicros = 16700; // 16.7 ms
  WidgetsBinding.instance.addTimingsCallback((List<FrameTiming> timings) {
    for (final timing in timings) {
      final totalMicros = timing.totalSpan.inMicroseconds;
      if (totalMicros > frameBudgetMicros) {
        final buildMs = (timing.buildDuration.inMicroseconds / 1000.0)
            .toStringAsFixed(1);
        final rasterMs = (timing.rasterDuration.inMicroseconds / 1000.0)
            .toStringAsFixed(1);
        final totalMs = (totalMicros / 1000.0).toStringAsFixed(1);
        perfLog(
          'frame overrun: total=${totalMs}ms (build=${buildMs}ms, raster=${rasterMs}ms)',
        );
      }
    }
  });
}
