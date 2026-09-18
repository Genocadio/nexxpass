import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'app/app.dart';
import 'core/rust/frb_generated.dart';
import 'features/autofill/autofill_bridge.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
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
