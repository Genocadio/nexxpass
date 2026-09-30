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
  // The AutofillService treats a silent bridge as a locked vault, so this line
  // is the one signal that distinguishes "locked" from "not answering".
  debugPrint('[NexxBridge] handler registered');
}

Future<Object?> _handleAutofillCall(MethodCall call) async {
  // Names only — never the values a method returns.
  debugPrint('[NexxBridge] <- ${call.method}');
  switch (call.method) {
    case 'isUnlocked':
      return VaultService.instance.isUnlockedAsync();
    case 'fillForPackage':
      return _recordsForPackage(call.arguments);
    case 'listRecords':
      return _listRecords();
    case 'fillPassword':
      final uuid = _argString(call.arguments, 'uuid');
      if (uuid.isEmpty) return const <int>[];
      return VaultService.instance.fillRecordPassword(uuid);
    case 'generatePassword':
      return _generatePassword(call.arguments);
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

/// Lists every saved login (uuid + non-secret display fields) for the vault
/// search screen behind the fill popup's "Search NexxPass" row.
///
/// Passwords are still fetched one at a time via `fillPassword`, and only
/// after the user has picked a record — the list itself never touches them.
Future<Map<String, Object?>> _listRecords() async {
  final unlocked = await VaultService.instance.isUnlockedAsync();
  if (!unlocked) {
    return const {
      'unlocked': false,
      'records': <Map<String, Object?>>[],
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

/// Generates a strong password for the autofill "Generate password" row.
///
/// Pure computation — no vault access — so it answers whether or not the
/// vault is locked. `length` is advisory and clamped to the generator's
/// supported range. Returns an empty string on any failure; the Kotlin side
/// then falls back to its own `SecureRandom` generator rather than dropping
/// the suggestion.
Future<String> _generatePassword(Object? arguments) async {
  var length = 20;
  if (arguments is Map) {
    final raw = arguments['length'];
    if (raw is num) length = raw.round();
  }
  if (length < 8) length = 8;
  if (length > 128) length = 128;
  try {
    return await VaultService.instance.generatePassword(
      rust.PasswordGeneratorOptions(
        length: length,
        useUppercase: true,
        useLowercase: true,
        useDigits: true,
        useSymbols: true,
        excludeAmbiguous: false,
      ),
    );
  } catch (_) {
    return '';
  }
}

String _argString(Object? arguments, String key) {
  if (arguments is! Map) return '';
  return (arguments[key] as String?) ?? '';
}

/// Finds the record a captured login would collide with (same username on the
/// same site). Returns null when nothing in the vault matches.
Future<rust.RecordListItem?> _findExistingMatch({
  required String recordTitle,
  required String username,
  required String url,
}) async {
  final existingItems = await VaultService.instance.listRecords();
  for (final item in existingItems) {
    if (username.isNotEmpty &&
        item.username.toLowerCase() == username.toLowerCase()) {
      if (item.title.toLowerCase() == recordTitle.toLowerCase() ||
          (url.isNotEmpty &&
              item.title.toLowerCase().contains(url.toLowerCase()))) {
        return item;
      }
    }
  }
  return null;
}

/// Persists a captured login.
///
/// `action` carries the user's decision for a capture that collides with an
/// existing record:
/// - `''` (default): detect the collision and **write nothing** — the response
///   reports `needsConfirmation: true` with the `existing` record and an
///   echo of the `capture`, so a human can decide first.
/// - `'update'`: overwrite the existing record in place.
/// - `'new'`: keep both and store the capture as a separate record.
Future<Map<String, Object?>> _saveCredential(Object? arguments) async {
  if (arguments is! Map) {
    return {'success': false, 'error': 'Invalid arguments'};
  }
  final title = _argString(arguments, 'title');
  final username = _argString(arguments, 'username');
  final password = _argString(arguments, 'password');
  final url = _argString(arguments, 'url');
  final package = _argString(arguments, 'package');
  final action = _argString(arguments, 'action');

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

  final capture = <String, dynamic>{
    'title': recordTitle,
    'username': username,
    'password': password,
    'url': url,
    'package': package,
  };

  final match = await _findExistingMatch(
    recordTitle: recordTitle,
    username: username,
    url: url,
  );

  if (match != null && action != 'new') {
    if (action != 'update') {
      // A login for this site already exists. Report the collision and let
      // the caller ask the user before anything is written.
      final existing = await VaultService.instance.getRecord(match.uuid);
      return {
        'success': false,
        'needsConfirmation': true,
        'existing': <String, Object?>{
          'uuid': existing.uuid,
          'title': existing.title,
          'username': existing.username,
        },
        'capture': capture,
      };
    }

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

/// Applies the user's decision to a capture previously reported as needing
/// confirmation.
///
/// [capture] is the `capture` map from the `needsConfirmation` response and
/// [action] is `'update'` or `'new'` (`'discard'` writes nothing).
Future<Map<String, Object?>> resolveAutofillSave(
  Map<String, dynamic> capture, {
  required String action,
}) {
  return _saveCredential({...capture, 'action': action});
}

/// A capture drained from the pending queue whose site already has a login:
/// nothing was written, and the user still has to decide.
class AutofillSaveConflict {
  const AutofillSaveConflict({
    required this.capture,
    required this.existing,
  });

  /// Capture fields (`title`, `username`, `password`, `url`, `package`).
  final Map<String, dynamic> capture;

  /// The colliding vault record (`uuid`, `title`, `username`).
  final Map<String, Object?> existing;
}

/// Outcome of draining pending autofill saves: [savedCount] records were
/// written, [conflicts] still need a user decision before any write.
class AutofillPendingSavesResult {
  const AutofillPendingSavesResult({
    required this.savedCount,
    required this.conflicts,
  });

  final int savedCount;
  final List<AutofillSaveConflict> conflicts;
}

/// Drains and saves any captured credentials queued while the vault was locked.
///
/// Captures that collide with an existing login are **not** written here: they
/// come back in [AutofillPendingSavesResult.conflicts] so the UI can ask the
/// user whether to update the record in place.
Future<AutofillPendingSavesResult> processPendingAutofillSaves() async {
  const none = AutofillPendingSavesResult(
    savedCount: 0,
    conflicts: <AutofillSaveConflict>[],
  );
  final unlocked = await VaultService.instance.isUnlockedAsync();
  if (!unlocked) return none;
  final raws = await AutofillPlatformService.instance.drainPendingSaves();
  if (raws.isEmpty) return none;
  var saved = 0;
  final conflicts = <AutofillSaveConflict>[];
  for (final raw in raws) {
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final result = await _saveCredential(map);
      if (result['success'] == true) {
        saved++;
      } else if (result['needsConfirmation'] == true) {
        conflicts.add(AutofillSaveConflict(
          capture:
              Map<String, dynamic>.from(result['capture']! as Map),
          existing: Map<String, Object?>.from(result['existing']! as Map),
        ));
      }
      // Other failures are dropped, exactly as before: a capture that can
      // never be written (e.g. empty password) must not ping-pong in the
      // queue forever.
    } catch (_) {}
  }
  return AutofillPendingSavesResult(savedCount: saved, conflicts: conflicts);
}