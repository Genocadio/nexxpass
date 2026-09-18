import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import '../../core/rust/frb_generated.dart';
import '../../services/vault_service.dart';

/// Method channel used by the Kotlin [AutofillService] to query the vault
/// through a Dart isolate that owns the flutter_rust_bridge binding.
const MethodChannel kAutofillBridgeChannel =
    MethodChannel('com.nexxserve.nexxpass/autofill');

/// Background-engine entrypoint for the Android AutofillService.
///
/// When the AutofillService cannot reach the already-running main engine, it
/// spawns its own background [FlutterEngine] that executes this function.
/// It initializes its own Rust binding (the native library is loaded once per
/// process, so the vault session state — including the unlocked DEK — is
/// shared) and answers autofill queries over [kAutofillBridgeChannel].
///
/// Marked `@pragma('vm:entry-point')` so the AOT tree shaker keeps it.
@pragma('vm:entry-point')
Future<void> autofillMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  try {
    await VaultService.instance.registerDbPath();
  } catch (_) {
    // No vault file yet — locked-state queries are still answered.
  }
  registerAutofillBridgeHandler();
}

/// Registers the autofill bridge handler on the current isolate's messenger.
///
/// Called from [autofillMain] (background engine) and from `main()` (main
/// engine, which the AutofillService reaches via the cached engine).
void registerAutofillBridgeHandler() {
  kAutofillBridgeChannel.setMethodCallHandler(_handleAutofillCall);
}

Future<Object?> _handleAutofillCall(MethodCall call) async {
  switch (call.method) {
    case 'isUnlocked':
      return VaultService.instance.isUnlockedAsync();
    case 'fillForPackage':
      return _recordsForPackage(call.arguments);
    case 'fillPassword':
      final uuid = _argString(call.arguments, 'uuid');
      if (uuid.isEmpty) return const <int>[];
      return VaultService.instance.fillRecordPassword(uuid);
    default:
      throw MissingPluginException('Unknown autofill method: ${call.method}');
  }
}

/// Builds the dataset list (never passwords) for a fill request.
///
/// `fillForPackage` is invoked only when the vault is unlocked. Returns:
/// `{'unlocked': bool, 'records': [{'uuid', 'title', 'username'}, ...]}`.
Future<Map<String, Object?>> _recordsForPackage(Object? arguments) async {
  final domain = _argString(arguments, 'domain');
  final package = _argString(arguments, 'package');

  final unlocked = await VaultService.instance.isUnlockedAsync();
  if (!unlocked) {
    return const {
      'unlocked': false,
      'records': <Map<String, Object?>>[],
    };
  }

  // A web context carries a real URL domain and is matched strictly.
  // Native apps expose no URL: fall back to listing all vault records so the
  // user can pick (there is no per-record package field yet).
  if (domain.isNotEmpty && domain != package) {
    final records = await VaultService.instance.fillRecordsForDomain(domain);
    return {
      'unlocked': true,
      'records': [
        for (final record in records)
          {
            'uuid': record.uuid,
            'title': record.title,
            'username': record.username,
          },
      ],
    };
  }

  final items = await VaultService.instance.listRecords();
  return {
    'unlocked': true,
    'records': [
      for (final item in items)
        {
          'uuid': item.uuid,
          'title': item.title,
          'username': item.username,
        },
    ],
  };
}

String _argString(Object? arguments, String key) {
  if (arguments is! Map) return '';
  return (arguments[key] as String?) ?? '';
}