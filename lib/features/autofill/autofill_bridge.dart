import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../core/constants/settings_store.dart';
import '../../core/rust_api.dart' as rust;
import '../../core/rust/frb_generated.dart';
import '../../services/totp_service.dart';
import '../../services/usage_service.dart';
import '../../services/vault_service.dart';
import 'external_lock.dart';
import 'external_unlock.dart';
import '../vault/providers/vault_provider.dart'
    show defaultFolderUuid, favoriteTag, withUris;
import 'autofill_platform_service.dart';

/// Method channel used by the Kotlin [AutofillService] to query the vault
/// through a Dart isolate that owns the flutter_rust_bridge binding.
const MethodChannel kAutofillBridgeChannel = MethodChannel(
  'com.nexxserve.nexxpass/autofill',
);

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
    await SettingsStore.initPrefsOnly();
    await VaultService.instance.setLockPolicy(
      timeoutSeconds: SettingsStore.autoLockTimeout,
      lockOnScreenLock: SettingsStore.lockOnScreenLock,
    );
  } catch (_) {
    // Defaults apply; a fill must not wait on preferences.
  }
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
bool _followingBlocklist = false;

/// Keeps the Android autofill service's copy of the blocklist current: the
/// whole list now, then every change. The service reads its copy before it
/// asks this bridge anything, so a blocked site gets nothing even while the
/// vault is locked. Called once by the main engine's bootstrap; off Android
/// the platform call does nothing.
void followBlocklistOnAndroid() {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
  if (_followingBlocklist) return;
  _followingBlocklist = true;
  void push() => unawaited(
    AutofillPlatformService.instance.setBlockedSites(
      SettingsStore.captureBlacklist,
    ),
  );
  push();
  SettingsStore.captureBlacklistChanges.addListener(push);
}

/// Moves the former Android "Excluded apps" list into the blocklist, once:
/// the blocklist is the one list now, and an app on it is kept out just as
/// an excluded app was. The old list is emptied only after the blocklist
/// holds every entry; until then Android still honours both.
Future<void> moveExcludedAppsToBlocklist() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
  try {
    final service = AutofillPlatformService.instance;
    final excluded = await service.getExcludedPackages();
    if (excluded.isEmpty) return;
    SettingsStore.captureBlacklist = [
      ...SettingsStore.captureBlacklist,
      ...excluded,
    ];
    final held = SettingsStore.captureBlacklist;
    if (excluded.every(held.contains)) {
      await service.setExcludedPackages(const []);
    }
  } catch (e) {
    debugPrint('[Autofill] Excluded apps not moved yet: $e');
  }
}

void registerAutofillBridgeHandler() {
  kAutofillBridgeChannel.setMethodCallHandler(_handleAutofillCall);
  // The AutofillService treats a silent bridge as a locked vault, so this line
  // is the one signal that distinguishes "locked" from "not answering".
  if (kDebugMode) debugPrint('[NexxBridge] handler registered');
}

Future<Object?> _handleAutofillCall(MethodCall call) async {
  // Names only — never the values a method returns.
  if (kDebugMode) debugPrint('[NexxBridge] <- ${call.method}');
  switch (call.method) {
    case 'isUnlocked':
      return VaultService.instance.isUnlockedAsync();
    case 'lockEpoch':
      return VaultService.instance.lockEpoch();
    case 'extendGrace':
      final ms =
          (call.arguments is Map
              ? (call.arguments as Map)['ms'] as int?
              : null) ??
          30000;
      await VaultService.instance.extendGrace(ms);
      return true;
    case 'onDeviceLocked':
      final locked = await VaultService.instance.onDeviceLocked();
      if (locked) {
        ExternalLock.onLocked?.call();
      }
      return locked;
    case 'blockCaptureSite':
      // A save prompt's "Never": keep NexxPass out of this site from now on.
      // Answers the entry stored (empty when the site was not usable), which
      // the service also keeps in its own copy of the list.
      final entry = SettingsStore.normalizeBlacklistEntry(
        _argString(call.arguments, 'site'),
      );
      return SettingsStore.blockCaptureSite(entry) ? entry : '';
    case 'fillForPackage':
      return _recordsForPackage(call.arguments);
    case 'listRecords':
      return _listRecords();
    case 'buildCxfExport':
      // For the system-mediated export: hands Kotlin the CXF document of the
      // unlocked vault. Throws (and thus fails the query) while locked — the
      // export activity unlocks in place first and checks `isUnlocked`.
      return VaultService.instance.buildCxfExport();
    case 'fillPassword':
      final uuid = _argString(call.arguments, 'uuid');
      if (uuid.isEmpty) return const <int>[];
      return VaultService.instance.fillRecordPassword(uuid);
    case 'fillCard':
      return _fillCard(call.arguments);
    case 'fillIdentity':
      return _fillIdentity(call.arguments);
    case 'generatePassword':
      return _generatePassword(call.arguments);
    case 'discoverPasskeysForRp':
      return _discoverPasskeysForRp(call.arguments);
    case 'passkeyPreflightCreate':
      return _passkeyPreflightCreate(call.arguments);
    case 'passkeyPreflightAssertion':
      return _passkeyPreflightAssertion(call.arguments);
    case 'passkeyCompleteCreate':
      return _passkeyCompleteCreate(call.arguments);
    case 'passkeyCompleteAssertion':
      return _passkeyCompleteAssertion(call.arguments);
    case 'saveCredential':
      return _saveCredential(call.arguments);
    case 'pickedRecord':
      return _pickedRecord(call.arguments);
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
        ExternalUnlock.onUnlocked?.call();
        return true;
      } catch (_) {
        return false;
      }
    case 'unlockWithPassword':
      if (call.arguments is! Map) return false;
      final password = (call.arguments as Map)['password'];
      if (password is! String || password.isEmpty) return false;
      final bytes = encodeMasterPassword(password);
      try {
        await VaultService.instance.unlockVault(bytes);
        ExternalUnlock.onUnlocked?.call();
        return true;
      } catch (_) {
        return false;
      }
    case 'verifyMasterPassword':
      if (call.arguments is! Map) return false;
      final password = (call.arguments as Map)['password'];
      if (password is! String || password.isEmpty) return false;
      final bytes = encodeMasterPassword(password);
      try {
        await VaultService.instance.verifyMasterPassword(bytes);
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
/// `fillForPackage` is invoked only when the vault is unlocked. `formKind`
/// (`"login"`, `"card"`, `"identity"` or `"any"`) decides which *kind* of
/// record may be offered, and `scheme` is the page's scheme.
/// Returns:
/// `{'unlocked': bool, 'records': [{'uuid', 'title', 'username',
/// 'recordType', 'cardBrand'}, ...], ...savePolicy}`, where the save policy
/// ([autofillSitePolicy]) says whether the site is blocked, whether the page
/// is plain http, and whether a save there would be kept.
@visibleForTesting
Future<Map<String, Object?>> recordsForPackageForTest(Object? arguments) =>
    _recordsForPackage(arguments);

Future<Map<String, Object?>> _recordsForPackage(Object? arguments) async {
  final domain = _argString(arguments, 'domain');
  final package = _argString(arguments, 'package');
  final policy = autofillSitePolicy(
    domain: domain,
    package: package,
    scheme: _argString(arguments, 'scheme'),
  );
  final unlocked = await VaultService.instance.isUnlockedAsync();
  // A blocked site is offered nothing, locked or not.
  if (!unlocked || policy['blocked'] == true) {
    return {
      'unlocked': unlocked,
      'records': const <Map<String, Object?>>[],
      ...policy,
    };
  }

  // The request goes to Rust as the service sent it: which record types the
  // form may see and the https-on-http refusal are decided there
  // (`vault/autofill_match.rs`), the one matcher every path shares.
  List<rust.AutofillRecord> matches = [];
  if (domain.isNotEmpty || package.isNotEmpty) {
    try {
      matches = await VaultService.instance.fillRecordsForRequest(
        domain,
        package,
        _argString(arguments, 'formKind'),
        _argString(arguments, 'scheme'),
      );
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
          'recordType': record.recordType,
          'cardBrand': record.cardBrand,
          // Rust already ordered these match_score → favorite → title, and
          // the Kotlin side renders the list as received — so the star stays
          // on its side of the bridge, where it was decided.
          'favorite': record.favorite,
        },
    ],
    ...policy,
  };
}

/// What the blocklist and the http rule allow for one autofill request:
/// `blocked` (the site or app is on the blocklist: no suggestions, no save
/// prompt), `insecure` (a plain-http page off this machine: the save prompt
/// warns) and `saveAllowed` (a save here would be kept, see
/// [SettingsStore.isUrlAllowedForCapture]).
@visibleForTesting
Map<String, Object?> autofillSitePolicy({
  required String domain,
  required String package,
  required String scheme,
}) {
  final blocked =
      SettingsStore.isDomainBlacklisted(domain) ||
      SettingsStore.isDomainBlacklisted(package);
  final url = domain.isEmpty
      ? ''
      : (scheme.isEmpty ? domain : '$scheme://$domain');
  return {
    'blocked': blocked,
    'insecure': SettingsStore.isInsecureUrl(url),
    'saveAllowed':
        !blocked && SettingsStore.isUrlAllowedForCapture(url, domain: package),
  };
}

/// A suggestion was picked (Android `AutofillPickActivity`, or the search
/// screen): note the use on this device and, for a login with a 2FA key,
/// hand back its current code to copy.
///
/// Never returns a password: the dataset is built from `fillPassword` and
/// friends. Returns an empty map when locked or when there is nothing to copy.
@visibleForTesting
Future<Map<String, Object?>> pickedRecordForTest(Object? arguments) =>
    _pickedRecord(arguments);

Future<Map<String, Object?>> _pickedRecord(Object? arguments) async {
  final uuid = _argString(arguments, 'uuid');
  final domain = _argString(arguments, 'domain');
  final kind = _argString(arguments, 'kind');
  if (uuid.isEmpty) return const {};
  if (!await VaultService.instance.isUnlockedAsync()) return const {};

  await UsageService.instance.recordUse(
    uuid,
    host: domain.isEmpty ? null : domain,
  );

  // A login picked in an app is tied to that app's signing certificate from
  // now on, so a look-alike app reusing the package name is not offered it.
  final appPin = _argString(arguments, 'appPin');
  if (kind == 'login' && domain.isEmpty && appPin.isNotEmpty) {
    try {
      final record = await VaultService.instance.getRecord(uuid);
      // A hand-picked "use in this app" may add a second build's pin; a
      // suggested pick only upgrades a record not yet pinned.
      final pinned = autofillPinAppUris(
        record.uris,
        appPin,
        addAlongside: _argBool(arguments, 'appPinAdd'),
      );
      if (pinned != null) {
        await VaultService.instance.updateRecord(withUris(record, pinned));
      }
    } catch (_) {
      // The fill does not depend on it; the next pick tries again.
    }
  }

  if (kind != 'login' || !SettingsStore.autofillCopyTotp) return const {};
  try {
    final record = await VaultService.instance.getRecord(uuid);
    final secret = record.totpSecret ?? record.login?.totp;
    if (secret == null || secret.isEmpty) return const {};
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final generated = await TotpService.instance.generate(secret, now);
    if (!generated.valid || generated.code.isEmpty) return const {};
    return {
      'totp': generated.code,
      'clearAfterMs': SettingsStore.clipboardTimeout * 1000,
    };
  } catch (_) {
    return const {};
  }
}

/// [uris] with [pin] (`android://<cert digest>@<package>`) standing for its
/// app, or `null` when nothing changes.
///
/// A bare `androidapp://<package>` entry is replaced by the pin; without one
/// the pin is added. A record that already pins the package to any
/// certificate is left alone: the pin proves which app the user meant, and a
/// second build of the app (another store's key) is added only by an explicit
/// "use in this app".
@visibleForTesting
List<rust.RecordUri>? autofillPinAppUris(
  List<rust.RecordUri> uris,
  String pin, {
  bool addAlongside = false,
}) {
  final package = _facetPackage(pin);
  if (package == null) return null;
  final pinnedHere = uris.where((u) => _facetPackage(u.uri) == package);
  if (pinnedHere.any((u) => u.uri.trim() == pin.trim())) return null;
  if (pinnedHere.isNotEmpty && !addAlongside) return null;
  final entry = rust.RecordUri(
    uri: pin.trim(),
    matchMode: 'exact',
    pattern: '',
  );
  var replaced = false;
  final out = <rust.RecordUri>[];
  for (final u in uris) {
    if (_barePackage(u.uri) == package) {
      if (!replaced) out.add(entry);
      replaced = true;
    } else {
      out.add(u);
    }
  }
  if (!replaced) out.add(entry);
  return out;
}

/// The package of `android://<digest>@<package>`; `null` for anything else.
String? _facetPackage(String uri) {
  final u = uri.trim();
  if (!u.toLowerCase().startsWith('android://')) return null;
  final at = u.indexOf('@');
  if (at < 0) return null;
  final digest = u.substring('android://'.length, at);
  if (digest.isEmpty || digest.contains(',')) return null;
  final package = u.substring(at + 1).split(RegExp(r'[/?#:]')).first.trim();
  return package.isEmpty ? null : package.toLowerCase();
}

/// The package of `androidapp://<package>`; `null` for anything else.
String? _barePackage(String uri) {
  final u = uri.trim();
  if (!u.toLowerCase().startsWith('androidapp://')) return null;
  final package = u
      .substring('androidapp://'.length)
      .split(RegExp(r'[/?#:]'))
      .first
      .trim();
  return package.isEmpty ? null : package.toLowerCase();
}

/// Decrypts one card record's details, after the user has picked it.
///
/// Returns the four values a card form can ask for, plus the expiry split so a
/// form with separate month/year inputs can be filled without re-parsing
/// `MMYY`. Never returns anything for a record that is not a card.
Future<Map<String, Object?>> _fillCard(Object? arguments) async {
  final uuid = _argString(arguments, 'uuid');
  if (uuid.isEmpty) {
    return const <String, Object?>{};
  }
  final unlocked = await VaultService.instance.isUnlockedAsync();
  if (!unlocked) return const <String, Object?>{};
  try {
    final secrets = await VaultService.instance.fillRecordCard(uuid);
    try {
      return {
        'cardholderName': _decodeUtf8(secrets.cardholderName),
        'number': _decodeUtf8(secrets.number),
        'code': _decodeUtf8(secrets.code),
        'expiryMonth': secrets.expiryMonth,
        'expiryYear': secrets.expiryYear,
        // A combined `MMYY` field is the common case and wants the two joined.
        'expiry': '${secrets.expiryMonth}${secrets.expiryYear}',
      };
    } finally {
      // The decoded strings are immutable and cannot be cleared, but the
      // buffers they were read out of are ours to wipe, and they hold the same
      // PAN and code in a form a heap scan would find long after the fill.
      for (final buffer in <Uint8List>[
        secrets.cardholderName,
        secrets.number,
        secrets.code,
      ]) {
        buffer.fillRange(0, buffer.length, 0);
      }
    }
  } catch (_) {
    return const <String, Object?>{};
  }
}

/// Returns the personal details an identity form can ask for, keyed by the
/// vault's own field names (`full_name`, `postal_code`, …).
///
/// Only the fields the record actually has are returned, so a form with a
/// single "Full name" box gets one key rather than nineteen blanks. Never
/// returns anything for a record that is not an identity.
Future<Map<String, Object?>> _fillIdentity(Object? arguments) async {
  final uuid = _argString(arguments, 'uuid');
  if (uuid.isEmpty) {
    return const <String, Object?>{};
  }
  final unlocked = await VaultService.instance.isUnlockedAsync();
  if (!unlocked) return const <String, Object?>{};
  try {
    final secrets = await VaultService.instance.fillRecordIdentity(uuid);
    try {
      return <String, Object?>{
        for (final entry in secrets.entries)
          entry.key: _decodeUtf8(entry.value),
      };
    } finally {
      // Same reasoning as `_fillCard`: the decoded strings cannot be cleared,
      // but the buffers holding a passport or SSN in byte form are ours.
      for (final buffer in secrets.values) {
        buffer.fillRange(0, buffer.length, 0);
      }
    }
  } catch (_) {
    return const <String, Object?>{};
  }
}

/// Lists every saved record (uuid + non-secret display fields) for the vault
/// search screen behind the fill popup's "Search NexxPass" row.
///
/// `recordType` and `cardBrand` let the caller separate logins from cards so a
/// payment form's search screen never lists a username. Secrets are still
/// fetched one at a time via `fillPassword` / `fillCard`, and only after the
/// user has picked a record — the list itself never touches them.
Future<Map<String, Object?>> _listRecords() async {
  final unlocked = await VaultService.instance.isUnlockedAsync();
  if (!unlocked) {
    return const {'unlocked': false, 'records': <Map<String, Object?>>[]};
  }
  final items = await VaultService.instance.listRecords();
  // Starred first (stable): the search screen behind "Search NexxPass" shows
  // the whole vault, and with several logins for one site the starred one is
  // the one the user is looking for.
  final favorites = <rust.RecordListItem>[];
  final rest = <rust.RecordListItem>[];
  for (final item in items) {
    (item.tags.contains(favoriteTag) ? favorites : rest).add(item);
  }
  return {
    'unlocked': true,
    'records': [
      for (final item in [...favorites, ...rest])
        {
          'uuid': item.uuid,
          'title': item.title,
          'username': item.username,
          'recordType': item.recordType,
          'cardBrand': item.cardBrand,
          'favorite': item.tags.contains(favoriteTag),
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

/// The stored passkeys scoped to `rpId`, projected for the credential
/// provider's picker (no private keys).
///
/// Invoked by the Kotlin `NexxPassCredentialProviderService` when the vault
/// is already unlocked. Returns an empty list when locked or on any failure
/// — the provider then offers no credential entries rather than hanging.
Future<List<Map<String, Object?>>> _discoverPasskeysForRp(
  Object? arguments,
) async {
  final rpId = _argString(arguments, 'rpId');
  final requestJson = _argString(arguments, 'requestJson');
  if (rpId.isEmpty) return const [];
  final unlocked = await VaultService.instance.isUnlockedAsync();
  if (!unlocked) {
    return const [];
  }
  try {
    final stored = await VaultService.instance.discoverPasskeys(rpId);
    var matched = stored;
    if (requestJson.isNotEmpty) {
      try {
        final opts = await VaultService.instance.parsePasskeyAssertionOptions(
          requestJson,
        );
        if (opts.allowCredentialIds.isNotEmpty) {
          final allowed = opts.allowCredentialIds.toSet();
          matched = stored
              .where((d) => allowed.contains(d.credentialId))
              .toList();
        }
      } catch (_) {
        // Fall back to returning all stored candidates for this RP if parsing fails.
      }
    }
    return [
      for (final d in matched)
        {
          'recordUuid': d.recordUuid,
          'credentialId': d.credentialId,
          'rpId': d.rpId,
          'rpName': d.rpName,
          'title': d.title,
          'userName': d.userName,
          'userDisplayName': d.userDisplayName,
          'username': d.userName ?? d.userDisplayName ?? d.title,
        },
    ];
  } catch (_) {
    return const [];
  }
}

/// Parses creation options and, when the vault is unlocked, lists existing
/// logins for `rpId` that do not yet carry a passkey so the in-place dialog
/// can offer to attach the new passkey to an existing entry.
Future<Map<String, Object?>> _passkeyPreflightCreate(Object? arguments) async {
  final requestJson = _argString(arguments, 'requestJson');
  if (requestJson.isEmpty) {
    return const {'ok': false, 'error': 'Missing requestJson'};
  }
  try {
    final opts = await VaultService.instance.parsePasskeyCreationOptions(
      requestJson,
    );
    final unlocked = await VaultService.instance.isUnlockedAsync();
    final candidateLogins = <Map<String, Object?>>[];
    if (unlocked) {
      try {
        final matches = await VaultService.instance.fillRecordsForDomain(
          opts.rpId,
          '',
          'login',
        );
        final seen = <String>{};
        for (final m in matches) {
          if (m.recordType != 'login' || !seen.add(m.uuid)) continue;
          try {
            final rec = await VaultService.instance.getRecord(m.uuid);
            if (rec.recordType != rust.RecordType.login ||
                rec.passkey != null) {
              continue;
            }
            candidateLogins.add({
              'uuid': rec.uuid,
              'title': rec.title,
              'username': rec.username,
            });
          } catch (e) {
            debugPrint('[Passkey] candidate ${m.uuid} skipped: $e');
          }
        }
        debugPrint(
          '[Passkey] preflightCreate rpId=${opts.rpId}: '
          '${matches.length} domain matches, '
          '${candidateLogins.length} attachable logins',
        );
      } catch (e) {
        debugPrint('[Passkey] candidate lookup failed: $e');
      }
    } else {
      debugPrint('[Passkey] preflightCreate: vault locked, no candidates');
    }
    return {
      'ok': true,
      'unlocked': unlocked,
      'rpId': opts.rpId,
      'rpName': opts.rpName ?? opts.rpId,
      'userName': opts.userName,
      'userDisplayName': opts.userDisplayName ?? opts.userName,
      'userVerification': opts.userVerification,
      'candidateLogins': candidateLogins,
    };
  } catch (e) {
    return {'ok': false, 'error': e.toString()};
  }
}

/// Parses assertion options for the in-place passkey sign-in ceremony.
Future<Map<String, Object?>> _passkeyPreflightAssertion(
  Object? arguments,
) async {
  final requestJson = _argString(arguments, 'requestJson');
  if (requestJson.isEmpty) {
    return const {'ok': false, 'error': 'Missing requestJson'};
  }
  try {
    final opts = await VaultService.instance.parsePasskeyAssertionOptions(
      requestJson,
    );
    final unlocked = await VaultService.instance.isUnlockedAsync();
    return {
      'ok': true,
      'unlocked': unlocked,
      'rpId': opts.rpId,
      'userVerification': opts.userVerification,
    };
  } catch (e) {
    return {'ok': false, 'error': e.toString()};
  }
}

/// Completes a passkey registration ceremony and persists the new credential.
Future<Map<String, Object?>> _passkeyCompleteCreate(Object? arguments) async {
  final origin = _argString(arguments, 'origin');
  final requestJson = _argString(arguments, 'requestJson');
  final attachRaw = _argString(arguments, 'attachToRecordUuid');
  final attachUuid = attachRaw.isEmpty ? null : attachRaw;
  final explicitFolder = _argString(arguments, 'folderUuid');
  if (origin.isEmpty || requestJson.isEmpty) {
    return const {'ok': false, 'error': 'Missing origin or requestJson'};
  }
  final unlocked = await VaultService.instance.isUnlockedAsync();
  if (!unlocked) {
    return const {'ok': false, 'error': 'Vault is locked'};
  }
  try {
    String? folderUuid;
    if (attachUuid == null) {
      final folders = await VaultService.instance.listFolders();
      if (explicitFolder.isNotEmpty &&
          folders.any((f) => f.uuid == explicitFolder)) {
        folderUuid = explicitFolder;
      } else {
        folderUuid = defaultFolderUuid(folders);
      }
      folderUuid ??= await VaultService.instance.addFolder(name: 'Personal');
    }
    var effectiveRequestJson = requestJson;
    final userVerified = _argBool(arguments, 'userVerified');
    try {
      final decoded = jsonDecode(effectiveRequestJson);
      if (decoded is Map<String, dynamic>) {
        decoded['userVerified'] = userVerified;
        if (decoded['publicKey'] is Map<String, dynamic>) {
          (decoded['publicKey'] as Map<String, dynamic>)['userVerified'] =
              userVerified;
        }
        effectiveRequestJson = jsonEncode(decoded);
      }
    } catch (_) {}

    final result = await VaultService.instance.registerPasskey(
      origin: origin,
      creationOptionsJson: effectiveRequestJson,
      recordUuid: attachUuid,
      folderUuid: folderUuid,
    );
    return {
      'ok': true,
      'recordUuid': result.recordUuid,
      'registrationResponseJson': result.responseJson,
    };
  } catch (e) {
    return {'ok': false, 'error': e.toString()};
  }
}

/// Completes a passkey assertion ceremony for [credentialId].
Future<Map<String, Object?>> _passkeyCompleteAssertion(
  Object? arguments,
) async {
  final origin = _argString(arguments, 'origin');
  final requestJson = _argString(arguments, 'requestJson');
  final credentialId = _argString(arguments, 'credentialId');
  if (origin.isEmpty || requestJson.isEmpty || credentialId.isEmpty) {
    return const {'ok': false, 'error': 'Missing assertion arguments'};
  }
  Uint8List? clientDataHash;
  if (arguments is Map) {
    final hashRaw = arguments['clientDataHash'];
    if (hashRaw is Uint8List) {
      clientDataHash = hashRaw;
    } else if (hashRaw is List) {
      clientDataHash = Uint8List.fromList(hashRaw.cast<int>());
    }
  }
  final unlocked = await VaultService.instance.isUnlockedAsync();
  if (!unlocked) {
    return const {'ok': false, 'error': 'Vault is locked'};
  }
  try {
    var effectiveRequestJson = requestJson;
    final userVerified = _argBool(arguments, 'userVerified');
    try {
      final decoded = jsonDecode(effectiveRequestJson);
      if (decoded is Map<String, dynamic>) {
        decoded['userVerified'] = userVerified;
        if (decoded['publicKey'] is Map<String, dynamic>) {
          (decoded['publicKey'] as Map<String, dynamic>)['userVerified'] =
              userVerified;
        }
        effectiveRequestJson = jsonEncode(decoded);
      }
    } catch (_) {}

    final result = await VaultService.instance.authenticatePasskey(
      origin: origin,
      assertionOptionsJson: effectiveRequestJson,
      credentialId: credentialId,
      clientDataHash: clientDataHash,
    );
    return {
      'ok': true,
      'recordUuid': result.recordUuid,
      'assertionResponseJson': result.responseJson,
    };
  } catch (e) {
    return {'ok': false, 'error': e.toString()};
  }
}

String _argString(Object? arguments, String key) {
  if (arguments is! Map) return '';
  return (arguments[key] as String?) ?? '';
}

/// Decodes a Rust `Vec<u8>` that carries UTF-8 text.
///
/// `String.fromCharCodes` would read those bytes as Latin-1 and turn
/// "José García" into "JosÃ© GarcÃ­a" — the Kotlin side already decodes with
/// `Charsets.UTF_8`, so this keeps the two halves of a fill consistent. The
/// fallback only exists so one corrupt buffer cannot abort a whole fill.
String _decodeUtf8(List<int> bytes) {
  try {
    return utf8.decode(bytes);
  } catch (_) {
    return String.fromCharCodes(bytes);
  }
}

/// Finds the record a capture would collide with.
///
/// Logins collide on username + site, because that is what a second capture of
/// the same form repeats. Cards have no username — they are stored with an
/// empty one — so matching them on `item.username` would never fire and every
/// re-capture of the same card would append another copy. A card is therefore
/// identified by its number, which is only available from the full record, so
/// the candidate list is narrowed by kind and title first and only those are
/// decrypted.
Future<rust.RecordListItem?> _findExistingMatch({
  required String recordTitle,
  required String username,
  required String url,
  required bool isCard,
  required bool isIdentity,
  required String cardNumber,
  required rust.IdentityData? identity,
}) async {
  final existingItems = await VaultService.instance.listRecords();
  if (isCard) {
    if (cardNumber.isEmpty) return null;
    for (final item in existingItems) {
      if (item.recordType != 'card') continue;
      if (item.title.toLowerCase() != recordTitle.toLowerCase()) continue;
      try {
        final full = await VaultService.instance.getRecord(item.uuid);
        if (full.card?.number == cardNumber) return item;
      } catch (_) {
        // A record that will not decrypt cannot be a match.
      }
    }
    return null;
  }
  if (isIdentity) {
    // The list gives only a title, so a candidate is narrowed to same-site
    // identity records and then confirmed by decrypting one — the same shape
    // as the card path, which compares numbers. Decrypting is bounded: these
    // are the site's own identity records, and a save is a user action.
    for (final item in existingItems) {
      if (item.recordType != 'identity') continue;
      if (item.title.toLowerCase() != recordTitle.toLowerCase()) continue;
      try {
        final full = await VaultService.instance.getRecord(item.uuid);
        if (_identityMatches(full.identity, identity)) return item;
      } catch (_) {
        // A record that will not decrypt cannot be a match.
      }
    }
    return null;
  }
  for (final item in existingItems) {
    if (item.recordType == 'card') continue;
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

/// Whether two identities are the same person.
///
/// Any one strong identifier is enough: a form that asks for the address
/// again rarely asks for the email, and requiring both would stack up a
/// duplicate for every checkout the user completes. A weak-only match is
/// refused, because two people share a postal code far more often than a name.
bool _identityMatches(rust.IdentityData? stored, rust.IdentityData? captured) {
  if (stored == null || captured == null) return false;
  bool same(String a, String b) =>
      a.trim().toLowerCase() == b.trim().toLowerCase();
  if (captured.email.isNotEmpty && same(stored.email, captured.email)) {
    return true;
  }
  if (captured.fullName.isNotEmpty &&
      same(stored.fullName, captured.fullName)) {
    return true;
  }
  if (captured.ssn.isNotEmpty && same(stored.ssn, captured.ssn)) {
    return true;
  }
  return false;
}

/// Persists a captured login, card, or identity.
///
/// `action` carries the user's decision for a capture that collides with an
/// existing record:
/// - `''` (default): detect the collision and **write nothing** — the response
///   reports `needsConfirmation: true` with the `existing` record and an
///   echo of the `capture`, so a human can decide first.
/// - `'update'`: overwrite the existing record in place.
/// - `'new'`: keep both and store the capture as a separate record.
///
/// Every record lives in a folder. `folderUuid` names the target explicitly
/// (a picker choice); without it the save lands in the starred folder, or the
/// only folder when the vault holds exactly one. Anything else answers
/// `needsFolder: true` with the folder list and an echo of the capture —
/// the caller asks the user and retries with `folderUuid` set.
Future<Map<String, Object?>> _saveCredential(Object? arguments) async {
  if (arguments is! Map) {
    return {'success': false, 'error': 'Invalid arguments'};
  }
  final title = _argString(arguments, 'title');
  final username = _argString(arguments, 'username');
  final password = _argString(arguments, 'password');
  final url = _argString(arguments, 'url');
  final package = _argString(arguments, 'package');
  // The capturing app's certificate pin, for a native capture (see
  // [autofillPinAppUris]); the record then fills only that app.
  final appPin = _argString(arguments, 'appPin');
  if (!SettingsStore.isUrlAllowedForCapture(url, domain: package)) {
    return {
      'success': false,
      'blocked': true,
      'error': 'Blocked by security settings',
    };
  }
  final action = _argString(arguments, 'action');
  final isCard = _argBool(arguments, 'card');
  final isIdentity = _argBool(arguments, 'identity');

  // A card has no password, a login has no card number, and an identity has
  // neither — so the three shapes are validated separately rather than by a
  // shared non-empty check that would accept the wrong one.
  final cardNumber = _argString(arguments, 'cardNumber');
  final cardholder = _argString(arguments, 'cardholderName');
  final expMonth = _argString(arguments, 'expMonth');
  final expYear = _argString(arguments, 'expYear');
  final cardCode = _argString(arguments, 'cardCode');

  final identity = isIdentity ? _identityFromArguments(arguments) : null;

  if (isCard) {
    if (cardNumber.isEmpty) {
      return {'success': false, 'error': 'Empty card number'};
    }
  } else if (isIdentity) {
    if (identity == null) {
      return {'success': false, 'error': 'Empty identity'};
    }
  } else if (password.isEmpty) {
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
            : (package.isNotEmpty
                  ? package
                  : (isCard
                        ? 'Saved card'
                        : (isIdentity ? 'Saved identity' : 'Saved Login'))));

  // A native capture is identified by its package as a first-class URI, not by
  // a "Captured from <pkg>" note: a note is not matchable, and the Rust
  // matcher reads the URI list.
  final uris = <rust.RecordUri>[
    if (url.isNotEmpty)
      rust.RecordUri(uri: url, matchMode: 'domain', pattern: ''),
    if (package.isNotEmpty && _facetPackage(appPin) == package.toLowerCase())
      rust.RecordUri(uri: appPin.trim(), matchMode: 'exact', pattern: '')
    else if (package.isNotEmpty)
      rust.RecordUri(
        uri: 'androidapp://$package',
        matchMode: 'domain',
        pattern: '',
      ),
  ];

  final capture = <String, dynamic>{
    'title': recordTitle,
    'username': username,
    'password': password,
    'url': url,
    'package': package,
    if (isCard) ...{
      'card': true,
      'cardNumber': cardNumber,
      'cardholderName': cardholder,
      'expMonth': expMonth,
      'expYear': expYear,
      'cardCode': cardCode,
    },
    // Echoed verbatim so a `resolveAutofillSave` retry rebuilds the same
    // identity instead of a login with an empty password.
    if (identity != null) ..._identityCaptureArgs(arguments),
  };

  final cardData = isCard
      ? rust.CardData(
          cardholderName: cardholder,
          number: cardNumber,
          expMonth: _parseIntOrNull(expMonth),
          expYear: _parseIntOrNull(expYear),
          code: cardCode,
          brand: _argString(arguments, 'cardBrand').isEmpty
              ? null
              : _argString(arguments, 'cardBrand'),
        )
      : null;

  // Cards are matched on their number, not a username: two cards for the same
  // merchant can share a holder name, and the number is what identifies one.
  final match = await _findExistingMatch(
    recordTitle: recordTitle,
    username: username,
    url: url,
    isCard: isCard,
    isIdentity: identity != null,
    cardNumber: cardNumber,
    identity: identity,
  );

  if (match != null && action != 'new') {
    if (action != 'update') {
      // A record for this site already exists. Report the collision and let
      // the caller ask the user before anything is written.
      final existing = await VaultService.instance.getRecord(match.uuid);
      return {
        'success': false,
        'needsConfirmation': true,
        'existing': <String, Object?>{
          'uuid': existing.uuid,
          'title': existing.title,
          'username': existing.username,
          'recordType': _recordTypeName(existing.recordType),
        },
        'capture': capture,
      };
    }

    final existing = await VaultService.instance.getRecord(match.uuid);
    final newRecordType = isCard
        ? rust.RecordType.card
        : (identity != null ? rust.RecordType.identity : existing.recordType);
    // Keep the existing record's identity unless this capture adds to it: a
    // second capture of the same site should not drop a URI it already had.
    final mergedUris = existing.uris.isEmpty
        ? uris
        : (appPin.isNotEmpty
                  ? autofillPinAppUris(existing.uris, appPin)
                  : null) ??
              existing.uris;
    // Merging per field, not per record: updating the phone of one record must
    // not wipe the name and address that same record already held.
    final mergedIdentity = (identity != null && existing.identity != null)
        ? rust.IdentityData(
            email: _preferNew(identity.email, existing.identity!.email),
            emails: identity.emails.isNotEmpty
                ? identity.emails
                : existing.identity!.emails,
            prefix: _preferNew(identity.prefix, existing.identity!.prefix),
            fullName: _preferNew(
              identity.fullName,
              existing.identity!.fullName,
            ),
            givenName: _preferNew(
              identity.givenName,
              existing.identity!.givenName,
            ),
            middleName: _preferNew(
              identity.middleName,
              existing.identity!.middleName,
            ),
            familyName: _preferNew(
              identity.familyName,
              existing.identity!.familyName,
            ),
            streetAddress: _preferNew(
              identity.streetAddress,
              existing.identity!.streetAddress,
            ),
            extendedAddress: _preferNew(
              identity.extendedAddress,
              existing.identity!.extendedAddress,
            ),
            fullAddress: _preferNew(
              identity.fullAddress,
              existing.identity!.fullAddress,
            ),
            locality: _preferNew(
              identity.locality,
              existing.identity!.locality,
            ),
            region: _preferNew(identity.region, existing.identity!.region),
            country: _preferNew(identity.country, existing.identity!.country),
            postalCode: _preferNew(
              identity.postalCode,
              existing.identity!.postalCode,
            ),
            phone: _preferNew(identity.phone, existing.identity!.phone),
            phones: identity.phones.isNotEmpty
                ? identity.phones
                : existing.identity!.phones,
            company: _preferNew(identity.company, existing.identity!.company),
            ssn: _preferNew(identity.ssn, existing.identity!.ssn),
            passportNumber: _preferNew(
              identity.passportNumber,
              existing.identity!.passportNumber,
            ),
            licenseNumber: _preferNew(
              identity.licenseNumber,
              existing.identity!.licenseNumber,
            ),
            linkedCardUuid:
                identity.linkedCardUuid ?? existing.identity!.linkedCardUuid,
          )
        : identity;
    // A capture only ever rewrites the fields it models — and `updateRecord`
    // stores exactly what it is handed, with no merge against the stored row.
    // This rebuild used to list just those fields, which meant capturing an
    // updated password silently destroyed the login's passkey credential (its
    // private key included), second password, custom fields, security
    // questions, password history and linked records. Everything the merge
    // above did not touch now rides across verbatim; only when the record
    // *type* changes does a typed payload get dropped, because the new type
    // cannot hold it and the core would refuse the write.
    final sameType = newRecordType == existing.recordType;
    final updated = rust.Record(
      uuid: existing.uuid,
      title: existing.title,
      username: isCard || identity != null ? existing.username : username,
      password: isCard || identity != null ? existing.password : password,
      url: existing.url ?? (url.isNotEmpty ? url : null),
      notes: existing.notes,
      totpSecret: existing.totpSecret,
      tags: existing.tags,
      createdAt: existing.createdAt,
      updatedAt: existing.updatedAt,
      recordType: newRecordType,
      card: isCard ? cardData : existing.card,
      identity: mergedIdentity,
      uris: mergedUris,
      login: sameType ? existing.login : null,
      secureNote: sameType ? existing.secureNote : null,
      sshKey: sameType ? existing.sshKey : null,
      wifi: sameType ? existing.wifi : null,
      database: sameType ? existing.database : null,
      apiCredential: sameType ? existing.apiCredential : null,
      environment: sameType ? existing.environment : null,
      passkey: sameType ? existing.passkey : null,
      customFields: existing.customFields,
      securityQuestions: existing.securityQuestions,
      passwordHistory: existing.passwordHistory,
      linkedRecords: existing.linkedRecords,
      favorite: existing.favorite,
      archived: existing.archived,
      // Capturing an update must not disturb the record's attachments or the
      // folder it was filed under.
      attachments: existing.attachments,
      folderUuid: existing.folderUuid,
      trashedAt: existing.trashedAt,
    );
    await VaultService.instance.updateRecord(updated);
    return {'success': true, 'updated': true, 'uuid': match.uuid};
  } else {
    // Every record lives in a folder: an explicit choice wins, then the
    // starred folder, then the vault's only folder. Multiple folders with
    // no star have no default — the caller asks and retries with
    // `folderUuid`.
    final folders = await VaultService.instance.listFolders();
    final explicit = _argString(arguments, 'folderUuid');
    String? folderUuid;
    if (explicit.isNotEmpty) {
      folderUuid = folders.any((f) => f.uuid == explicit) ? explicit : null;
    } else if (folders.length == 1) {
      folderUuid = folders.first.uuid;
    } else {
      final starred = folders.where((f) => f.favorite).toList();
      folderUuid = starred.isNotEmpty ? starred.first.uuid : null;
    }
    if (folderUuid == null) {
      return {
        'success': false,
        'needsFolder': true,
        'capture': capture,
        'folders': [
          for (final f in folders) {'uuid': f.uuid, 'name': f.name},
        ],
      };
    }
    final newRec = rust.NewRecord(
      title: recordTitle,
      username: username,
      password: password,
      url: url.isNotEmpty ? url : null,
      notes: null,
      tags: const ['autofill'],
      folderUuid: folderUuid,
      recordType: isCard
          ? rust.RecordType.card
          : (identity != null
                ? rust.RecordType.identity
                : rust.RecordType.login),
      card: cardData,
      identity: identity,
      uris: uris,
    );
    final uuid = await VaultService.instance.addRecord(newRec);
    return {'success': true, 'updated': false, 'uuid': uuid};
  }
}

String _recordTypeName(rust.RecordType type) {
  if (type == rust.RecordType.card) return 'card';
  if (type == rust.RecordType.identity) return 'identity';
  return 'login';
}

/// The captured identity, or `null` when every field is empty.
///
/// A capture of nothing is rejected rather than stored: Android requires a
/// non-empty `SaveInfo` value, so an all-blank form means the form was
/// misread, and an empty record is worse than no record.
rust.IdentityData? _identityFromArguments(Object? arguments) {
  final email = _argString(arguments, 'identityEmail');
  final phone = _argString(arguments, 'identityPhone');
  final data = rust.IdentityData(
    email: email,
    emails: email.isNotEmpty ? [email] : const [],
    prefix: '',
    fullName: _argString(arguments, 'identityFullName'),
    givenName: _argString(arguments, 'identityGivenName'),
    middleName: _argString(arguments, 'identityMiddleName'),
    familyName: _argString(arguments, 'identityFamilyName'),
    streetAddress: _argString(arguments, 'identityStreetAddress'),
    extendedAddress: _argString(arguments, 'identityExtendedAddress'),
    fullAddress: _argString(arguments, 'identityFullAddress'),
    locality: _argString(arguments, 'identityLocality'),
    region: _argString(arguments, 'identityRegion'),
    country: _argString(arguments, 'identityCountry'),
    postalCode: _argString(arguments, 'identityPostalCode'),
    phone: phone,
    phones: phone.isNotEmpty ? [phone] : const [],
    company: _argString(arguments, 'identityCompany'),
    ssn: _argString(arguments, 'identitySsn'),
    passportNumber: _argString(arguments, 'identityPassportNumber'),
    licenseNumber: _argString(arguments, 'identityLicenseNumber'),
    linkedCardUuid: null,
  );
  final populated = [
    data.email,
    data.fullName,
    data.givenName,
    data.middleName,
    data.familyName,
    data.streetAddress,
    data.extendedAddress,
    data.fullAddress,
    data.locality,
    data.region,
    data.country,
    data.postalCode,
    data.phone,
    data.company,
    data.ssn,
    data.passportNumber,
    data.licenseNumber,
  ].where((value) => value.isNotEmpty).length;
  // Two fields is the floor below which a "name" and a "phone" are as likely
  // to be a newsletter signup as a person.
  return populated < 2 ? null : data;
}

/// The identity fields to echo back in the `capture` map, for a retry.
///
/// `identity` must be a real `bool`, not the string `'true'`: the retry is
/// re-parsed by the same code as the original capture, and a string would
/// fail the identity check and be saved as a login with no password.
Map<String, dynamic> _identityCaptureArgs(Object? arguments) {
  const keys = [
    'identityFullName',
    'identityEmail',
    'identityGivenName',
    'identityMiddleName',
    'identityFamilyName',
    'identityStreetAddress',
    'identityExtendedAddress',
    'identityFullAddress',
    'identityLocality',
    'identityRegion',
    'identityCountry',
    'identityPostalCode',
    'identityPhone',
    'identityCompany',
    'identitySsn',
    'identityPassportNumber',
    'identityLicenseNumber',
  ];
  return {
    'identity': true,
    for (final key in keys) key: _argString(arguments, key),
  };
}

/// Keeps the capture's value, falling back to the stored one when blank.
///
/// A save usually carries a subset of the fields — Android only reports the
/// ones the form actually had — so "empty" means "not captured", not "cleared".
/// Overwriting with the empty value would delete a name the user did not retype.
String _preferNew(String captured, String stored) =>
    captured.trim().isEmpty ? stored : captured;

int? _parseIntOrNull(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  return int.tryParse(trimmed);
}

bool _argBool(Object? arguments, String key) {
  if (arguments is! Map) return false;
  return arguments[key] == true;
}

/// Applies the user's decision to a capture previously reported as needing
/// confirmation.
///
/// [capture] is the `capture` map from the `needsConfirmation` (or
/// `needsFolder`) response and [action] is `'update'`, `'new'`, or `''`
/// to re-detect collisions and ask again (`'discard'` writes nothing).
/// [folderUuid] names the folder for a save the caller was asked to file.
Future<Map<String, Object?>> resolveAutofillSave(
  Map<String, dynamic> capture, {
  required String action,
  String? folderUuid,
}) {
  return _saveCredential({
    ...capture,
    'action': action,
    'folderUuid': ?folderUuid,
  });
}

/// A capture drained from the pending queue whose site already has a login:
/// nothing was written, and the user still has to decide.
class AutofillSaveConflict {
  const AutofillSaveConflict({required this.capture, required this.existing});

  /// Capture fields (`title`, `username`, `password`, `url`, `package`).
  final Map<String, dynamic> capture;

  /// The colliding vault record (`uuid`, `title`, `username`).
  final Map<String, Object?> existing;
}

/// A capture that could not be filed automatically: the vault holds several
/// folders and none is starred, so the user has to pick one.
class AutofillFolderChoice {
  const AutofillFolderChoice({required this.capture});

  /// Capture fields, echoed by the bridge — pass them to
  /// [resolveAutofillSave] with the chosen `folderUuid`.
  final Map<String, dynamic> capture;
}

/// Outcome of draining pending autofill saves: [savedCount] records were
/// written; [conflicts] and [folderChoices] still need a user decision
/// before any write.
class AutofillPendingSavesResult {
  const AutofillPendingSavesResult({
    required this.savedCount,
    required this.conflicts,
    this.folderChoices = const [],
  });

  final int savedCount;
  final List<AutofillSaveConflict> conflicts;
  final List<AutofillFolderChoice> folderChoices;
}

/// Drains and saves any captured credentials queued while the vault was locked.
///
/// Captures that collide with an existing login are **not** written here: they
/// come back in [AutofillPendingSavesResult.conflicts] so the UI can ask the
/// user whether to update the record in place. Captures with no default
/// folder come back in [AutofillPendingSavesResult.folderChoices].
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
  final folderChoices = <AutofillFolderChoice>[];
  for (final raw in raws) {
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final result = await _saveCredential(map);
      if (result['success'] == true) {
        saved++;
      } else if (result['needsConfirmation'] == true) {
        conflicts.add(
          AutofillSaveConflict(
            capture: Map<String, dynamic>.from(result['capture']! as Map),
            existing: Map<String, Object?>.from(result['existing']! as Map),
          ),
        );
      } else if (result['needsFolder'] == true) {
        folderChoices.add(
          AutofillFolderChoice(
            capture: Map<String, dynamic>.from(result['capture']! as Map),
          ),
        );
      }
      // Other failures are dropped, exactly as before: a capture that can
      // never be written (e.g. empty password) must not ping-pong in the
      // queue forever.
    } catch (_) {}
  }
  return AutofillPendingSavesResult(
    savedCount: saved,
    conflicts: conflicts,
    folderChoices: folderChoices,
  );
}
