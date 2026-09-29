import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import '../../core/rust/api/core.dart' as rust;
import '../../core/rust/frb_generated.dart';
import '../../services/vault_service.dart';
import 'autofill_platform_service.dart';


/// Method channel used by the Kotlin [AutofillService] to query the vault
/// through a Dart isolate that owns the flutter_rust_bridge binding.
const MethodChannel kAutofillBridgeChannel =
    MethodChannel('com.nexxserve.nexxpass/autofill');

/// Body of the background engine's entrypoint.
///
/// The AutofillService spawns its own background [FlutterEngine] when the app's
/// engine is not running, and that engine executes `autofillMain`.  This sets
/// the engine up: the Rust binding is loaded once per process, so the vault
/// session state (including the unlocked DEK) is shared with the app, and
/// queries are then answered over [kAutofillBridgeChannel].
///
/// `autofillMain` itself is deliberately declared in `lib/main.dart`, **not**
/// here — see the comment on it there.  Everything that does not have to be in
/// the root library lives here.
Future<void> runAutofillBridge() async {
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
    case 'saveCredential':
      return _saveCredential(call.arguments);
    case 'getBiometricAuthInfo':
      final available = await VaultService.instance.biometricSlotExists();
      if (!available) return null;
      final meta = await VaultService.instance.loadBiometricMeta();
      if (meta == null) return null;
      return {
        'keyAlias': meta.keyAlias,
        'iv': meta.gcmIv,
        'wrappedSecret': meta.wrappedSecret,
        'enrolledAt': meta.enrolledAt,
        'backing': meta.backing,
      };
    case 'unlockBiometric':
      if (call.arguments is! Map) return false;
      final secretRaw = (call.arguments as Map)['secret'];
      Uint8List secretBytes;
      if (secretRaw is Uint8List) {
        secretBytes = secretRaw;
      } else if (secretRaw is List) {
        secretBytes = Uint8List.fromList(secretRaw.cast<int>());
      } else {
        return false;
      }
      try {
        await VaultService.instance.unlockWithBiometricSecret(secretBytes);
        return true;
      } catch (_) {
        return false;
      }
    case 'unlockWithPassword':
      if (call.arguments is! Map) return false;
      final password = (call.arguments as Map)['password'];
      if (password is! String || password.isEmpty) return false;
      final bytes = Uint8List.fromList(password.codeUnits);
      try {
        await VaultService.instance.unlockVault(bytes);
        return true;
      } catch (_) {
        return false;
      }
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

  // Pass both domain and package to Rust in a single call.
  // Rust handles domain matching (browser) and package matching (native app)
  // independently, then deduplicates results.
  List<rust.AutofillRecord> matches = [];
  if (domain.isNotEmpty || package.isNotEmpty) {
    try {
      matches = await VaultService.instance.fillRecordsForDomain(domain, package);
    } catch (_) {}
  }

  if (matches.isNotEmpty) {
    return {
      'unlocked': true,
      'records': [
        for (final record in matches)
          {
            'uuid': record.uuid,
            'title': record.title,
            'username': record.username,
          },
      ],
    };
  }

  return {
    'unlocked': true,
    'records': [
      for (final record in matches)
        {
          'uuid': record.uuid,
          'title': record.title,
          'username': record.username,
        },
    ],
  };
}

String _argString(Object? arguments, String key) {
  if (arguments is! Map) return '';
  return (arguments[key] as String?) ?? '';
}

Future<Map<String, Object?>> _saveCredential(Object? arguments) async {
  if (arguments is! Map) {
    return {'success': false, 'error': 'Invalid arguments'};
  }
  final title = _argString(arguments, 'title');
  final username = _argString(arguments, 'username');
  final password = _argString(arguments, 'password');
  final url = _argString(arguments, 'url');
  final package = _argString(arguments, 'package');

  if (password.isEmpty) {
    return {'success': false, 'error': 'Empty password'};
  }

  final unlocked = await VaultService.instance.isUnlockedAsync();
  if (!unlocked) {
    return {'success': false, 'error': 'Vault is locked'};
  }

  final recordTitle = title.isNotEmpty
      ? title
      : (url.isNotEmpty
          ? url
          : (package.isNotEmpty ? package : 'Saved Login'));

  final existingItems = await VaultService.instance.listRecords();
  rust.RecordListItem? match;
  for (final item in existingItems) {
    if (username.isNotEmpty &&
        item.username.toLowerCase() == username.toLowerCase()) {
      if (item.title.toLowerCase() == recordTitle.toLowerCase() ||
          (url.isNotEmpty &&
              item.title.toLowerCase().contains(url.toLowerCase()))) {
        match = item;
        break;
      }
    }
  }

  if (match != null) {
    final existing = await VaultService.instance.getRecord(match.uuid);
    final updated = rust.Record(
      uuid: existing.uuid,
      title: existing.title,
      username: username.isNotEmpty ? username : existing.username,
      password: password,
      url: existing.url ?? (url.isNotEmpty ? url : null),
      notes: existing.notes,
      totpSecret: existing.totpSecret,
      tags: existing.tags,
      createdAt: existing.createdAt,
      updatedAt: existing.updatedAt,
    );
    await VaultService.instance.updateRecord(updated);
    return {'success': true, 'updated': true, 'uuid': match.uuid};
  } else {
    final newRec = rust.NewRecord(
      title: recordTitle,
      username: username,
      password: password,
      url: url.isNotEmpty ? url : null,
      notes: package.isNotEmpty ? 'Captured from $package' : null,
      tags: const ['autofill'],
    );
    final uuid = await VaultService.instance.addRecord(newRec);
    return {'success': true, 'updated': false, 'uuid': uuid};
  }
}

/// Drains and saves any captured credentials queued while the vault was locked.
Future<int> processPendingAutofillSaves() async {
  final unlocked = await VaultService.instance.isUnlockedAsync();
  if (!unlocked) return 0;
  final raws = await AutofillPlatformService.instance.drainPendingSaves();
  if (raws.isEmpty) return 0;
  var count = 0;
  for (final raw in raws) {
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      await _saveCredential(map);
      count++;
    } catch (_) {}
  }
  return count;
}