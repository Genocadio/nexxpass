import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'app/app.dart';
import 'core/constants/settings_store.dart';
import 'core/rust/frb_generated.dart';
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

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SettingsStore.init();
  await RustLib.init();
  // Serve autofill queries from the main engine's isolate so the
  // AutofillService can reach the Rust bridge without a background engine.
  registerAutofillBridgeHandler();
  runApp(
    const ProviderScope(
      child: NexxPassApp(),
    ),
  );
}
