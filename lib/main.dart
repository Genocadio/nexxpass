import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app/bootstrap.dart';
import 'core/utils/perf_log.dart';
import 'features/autofill/autofill_bridge.dart';

/// Background-engine entrypoint used by the Android AutofillService.
///
/// This **must** be declared in the root library — the one that declares
/// `main()` — and not merely imported here.  Flutter resolves a custom engine
/// entrypoint with `Dart_GetField(Dart_RootLibrary(), name)`, which only looks
/// at the top-level declarations of that one library.  Declaring it in
/// `features/autofill/autofill_bridge.dart` makes the engine log
///
///     Could not resolve main entrypoint function.
///     Could not create root isolate.
///
/// and start with no Dart isolate at all, so the service's bridge silently
/// never answers.  In practice that means autofill can only ever work while the
/// NexxPass app happens to be open — the vault looks unreachable, and unlocking
/// from inside the autofill flow fails.
///
/// `@pragma('vm:entry-point')` keeps it through the AOT tree shaker.
@pragma('vm:entry-point')
Future<void> autofillMain() => runAutofillBridge();

void main() {
  if (!kDebugMode) {
    debugPrint = (String? message, {int? wrapWidth}) {};
  }
  // The very first line of Dart that runs. If a launch is ever a blank screen
  // and this line is absent from `logcat`, the problem is above Dart — the
  // isolate never executed — not in any Flutter-side startup code.
  debugPrint('[Main] entrypoint entered');
  perfLog('main entrypoint entered');
  WidgetsFlutterBinding.ensureInitialized();
  initJankInstrumentation();
  // Startup initialization (settings + Rust bridge) is deferred into
  // [NexxPassBootstrap] so the launch can never hang on a blank screen: the
  // first frame renders a spinner, and a timeout turns into a retry instead of
  // a force-kill. See `lib/app/bootstrap.dart`.
  runApp(const ProviderScope(child: NexxPassBootstrap()));
}
