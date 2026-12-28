import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Thin wrapper around the native Android autofill host channel.
///
/// The AutofillService itself is registered in `AndroidManifest.xml` and
/// managed by the operating system; this service reports/controls its
/// on-device status and the in-app fill toggle.
///
/// All calls are best-effort: on platforms or tests where the channel is not
/// registered they degrade to safe defaults so the UI is never blocked.
abstract class AutofillPlatformService {
  const AutofillPlatformService();

  static AutofillPlatformService _instance =
      const ChannelAutofillPlatformService();

  /// The active autofill platform service.
  static AutofillPlatformService get instance => _instance;

  /// Replace the service instance (tests substitute a fake).
  ///
  /// **Always** reset in `tearDown`:
  /// ```dart
  /// AutofillPlatformService.instance = const ChannelAutofillPlatformService();
  /// ```
  @visibleForTesting
  static set instance(AutofillPlatformService service) => _instance = service;

  /// Whether NexxPass is the device's active autofill provider (set in
  /// Android Settings > Autofill).
  Future<bool> isActive();

  /// Whether in-app fill suggestions are enabled (persisted preference).
  Future<bool> isFillEnabled();

  /// Sets the persisted in-app fill toggle.
  Future<void> setFillEnabled(bool enabled);

  /// The installed Chromium browsers that say whether they hand their forms
  /// to the autofill service ("Autofill using another service"). Empty off
  /// Android, and for browsers too old to say.
  Future<List<BrowserAutofillMode>> browserAutofillStatus() async => const [];

  /// Opens a browser's settings so the user can switch it to the autofill
  /// service. False when it could not be opened.
  Future<bool> openBrowserAutofillSettings(String packageName) async => false;

  /// Whether a filled-in form asks to save what was typed (logins, cards,
  /// details).
  Future<bool> isSaveOffersEnabled();

  /// Turns the offer to save on or off.
  Future<void> setSaveOffersEnabled(bool enabled);

  /// Whether suggestions ride the keyboard's inline suggestion strip
  /// (Android 11+ `InlinePresentation`) instead of only the dropdown below
  /// the form field.
  Future<bool> isInlineSuggestions();

  /// Sets where autofill suggestions appear: the keyboard toolbar (`true`)
  /// or a dropdown list below the form field (`false`).
  Future<void> setInlineSuggestions(bool enabled);

  /// User-managed Android package names excluded from both autofill
  /// suggestions and save prompts.
  /// The former "Excluded apps" list, read once to move it into the
  /// blocklist ([moveExcludedAppsToBlocklist]).
  Future<List<String>> getExcludedPackages();

  /// Replaces the persisted set of excluded Android package names.
  Future<List<String>> setExcludedPackages(List<String> packages);

  /// Hands the blocklist to the Android autofill service, which keeps its
  /// own copy so a blocked site gets nothing even while the vault is locked.
  /// Does nothing off Android.
  Future<void> setBlockedSites(List<String> sites) async {}

  /// Lists launchable installed Android apps (`packageName` + `label`) for
  /// picking an app to exclude. Returns empty on non-Android platforms.
  Future<List<Map<String, String>>> listInstalledApps();

  /// Opens the Android-autofill settings so the user can pick NexxPass as the
  /// system autofill provider.
  Future<void> openSettings();

  /// Drains any captured credentials queued while the vault was locked.
  Future<List<String>> drainPendingSaves();

  /// Re-queues a captured credential (as JSON, same shape the drain returns)
  /// that could not be persisted yet — e.g. a conflict the user has not
  /// confirmed, or a drain in a flow that must not block on a dialog.
  Future<void> addPendingSave(String json);

  /// Whether the current app activity was started to fulfill an autofill unlock.
  Future<bool> isAutofillUnlock();

  /// Whether the auto-lock must defer: an autofill unlock session is in the
  /// foreground, or a multi-step autofill flow elsewhere is still live (the
  /// native side's flow window, refreshed by every fill request and unlock).
  ///
  /// Unlike [isAutofillUnlock] this is about *time*, not activities — it is
  /// the question the background lock asks before dropping the vault open in
  /// the middle of a login the user is already halfway through.
  Future<bool> shouldSuppressAutoLock();

  /// Completes the autofill unlock session and dismisses the activity back to the target app.
  Future<void> finishAutofillUnlock();

  /// Synchronizes non-sensitive credential identities (`uuid`, `title`,
  /// `username`, `domain`, `favorite` — never passwords) to the system store
  /// (macOS / iOS) and shared App Group identity index.
  Future<void> syncCredentialIdentities(List<Map<String, dynamic>> records);

  /// Registers callbacks invoked by the native macOS AutoFill host and Menu Bar
  /// agent when a single credential's password, TOTP code, or Passkey ceremony
  /// (WebAuthn registration / assertion) is requested on demand.
  void registerOnDemandPasswordHandler(
    Future<String?> Function(String uuid)? handler, {
    Future<String?> Function(String uuid)? totpHandler,
    Future<Map<String, dynamic>?> Function(List<String> uuids)?
    totpBatchHandler,
    Future<Map<String, dynamic>?> Function(Map<String, dynamic> args)?
    createRecordHandler,
    Future<String?> Function({
      required String rpId,
      required String userName,
      required String userHandleB64u,
      required String clientDataHashB64u,
      String? recordUuid,
    })?
    passkeyRegisterHandler,
    Future<String?> Function({
      required String rpId,
      required String credentialIdB64u,
      required String clientDataHashB64u,
    })?
    passkeyAssertionHandler,
  });
}

/// Production implementation backed by the `com.nexxserve.nexxpass/autofill_host`
/// channel hosted by [MainActivity].
class ChannelAutofillPlatformService extends AutofillPlatformService {
  const ChannelAutofillPlatformService();

  static const MethodChannel _channel = MethodChannel(
    'com.nexxserve.nexxpass/autofill_host',
  );

  @override
  Future<bool> isActive() async {
    try {
      final res = await _channel.invokeMethod<bool>('isActive');
      if (res != null) return res;
      return !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;
    } on PlatformException {
      return !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;
    } on MissingPluginException {
      return !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;
    }
  }

  @override
  Future<bool> isFillEnabled() async {
    try {
      return await _channel.invokeMethod<bool>('isFillEnabled') ?? true;
    } on PlatformException {
      return true;
    } on MissingPluginException {
      return true;
    }
  }

  @override
  Future<void> setFillEnabled(bool enabled) async {
    try {
      await _channel.invokeMethod<void>('setFillEnabled', {'enabled': enabled});
    } on PlatformException {
      // Best-effort — the toggle is persisted natively.
    } on MissingPluginException {
      // Best-effort.
    }
  }

  @override
  Future<List<BrowserAutofillMode>> browserAutofillStatus() async {
    try {
      final raw = await _channel.invokeMethod<List<Object?>>(
        'browserAutofillStatus',
      );
      return [
        for (final item in raw ?? const <Object?>[])
          if (item is Map)
            BrowserAutofillMode(
              packageName: item['package'] as String? ?? '',
              label: item['label'] as String? ?? '',
              usesAutofillService: item['usesAutofillService'] == true,
            ),
      ];
    } on PlatformException {
      return const [];
    } on MissingPluginException {
      return const [];
    }
  }

  @override
  Future<bool> openBrowserAutofillSettings(String packageName) async {
    try {
      return await _channel.invokeMethod<bool>('openBrowserAutofillSettings', {
            'package': packageName,
          }) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> isSaveOffersEnabled() async {
    try {
      return await _channel.invokeMethod<bool>('isSaveOffersEnabled') ?? true;
    } on PlatformException {
      return true;
    } on MissingPluginException {
      return true;
    }
  }

  @override
  Future<void> setSaveOffersEnabled(bool enabled) async {
    try {
      await _channel.invokeMethod<void>('setSaveOffersEnabled', {
        'enabled': enabled,
      });
    } on PlatformException {
      // Best-effort — the choice is persisted natively.
    } on MissingPluginException {
      // Best-effort.
    }
  }

  @override
  Future<bool> isInlineSuggestions() async {
    try {
      return await _channel.invokeMethod<bool>('isInlineSuggestions') ?? true;
    } on PlatformException {
      return true;
    } on MissingPluginException {
      return true;
    }
  }

  @override
  Future<void> setInlineSuggestions(bool enabled) async {
    try {
      await _channel.invokeMethod<void>('setInlineSuggestions', {
        'enabled': enabled,
      });
    } on PlatformException {
      // Best-effort — the choice is persisted natively.
    } on MissingPluginException {
      // Best-effort.
    }
  }

  @override
  Future<List<String>> getExcludedPackages() async {
    try {
      final list = await _channel.invokeListMethod<String>(
        'getExcludedPackages',
      );
      return list ?? const <String>[];
    } on PlatformException {
      return const <String>[];
    } on MissingPluginException {
      return const <String>[];
    }
  }

  @override
  Future<List<String>> setExcludedPackages(List<String> packages) async {
    try {
      final list = await _channel.invokeListMethod<String>(
        'setExcludedPackages',
        {'packages': packages},
      );
      return list ?? packages;
    } on PlatformException {
      return packages;
    } on MissingPluginException {
      return packages;
    }
  }

  @override
  Future<void> setBlockedSites(List<String> sites) async {
    try {
      await _channel.invokeMethod<void>('setBlockedSites', {'sites': sites});
    } on PlatformException {
      // Best-effort: the app's own check still runs once unlocked.
    } on MissingPluginException {
      // Not Android, or an engine without the activity's channels.
    }
  }

  @override
  Future<List<Map<String, String>>> listInstalledApps() async {
    try {
      final raw = await _channel.invokeListMethod<dynamic>('listInstalledApps');
      if (raw == null) return const <Map<String, String>>[];
      return raw
          .whereType<Map>()
          .map(
            (m) => <String, String>{
              'packageName': (m['packageName'] ?? '').toString(),
              'label': (m['label'] ?? '').toString(),
            },
          )
          .where((m) => m['packageName']!.isNotEmpty)
          .toList(growable: false);
    } on PlatformException {
      return const <Map<String, String>>[];
    } on MissingPluginException {
      return const <Map<String, String>>[];
    }
  }

  @override
  Future<void> openSettings() async {
    try {
      await _channel.invokeMethod<void>('openSettings');
    } on PlatformException {
      // Best-effort.
    } on MissingPluginException {
      // Best-effort.
    }
  }

  @override
  Future<List<String>> drainPendingSaves() async {
    try {
      final list = await _channel.invokeListMethod<String>('drainPendingSaves');
      return list ?? const <String>[];
    } on PlatformException {
      return const <String>[];
    } on MissingPluginException {
      return const <String>[];
    }
  }

  @override
  Future<void> addPendingSave(String json) async {
    try {
      await _channel.invokeMethod<void>('addPendingSave', {'json': json});
    } on PlatformException {
      // Best-effort — the queue lives in encrypted native storage.
    } on MissingPluginException {
      // Best-effort.
    }
  }

  @override
  Future<bool> isAutofillUnlock() async {
    try {
      return await _channel.invokeMethod<bool>('isAutofillUnlock') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> shouldSuppressAutoLock() async {
    try {
      return await _channel.invokeMethod<bool>('shouldSuppressAutoLock') ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<void> finishAutofillUnlock() async {
    try {
      await _channel.invokeMethod<void>('finishAutofillUnlock');
    } on PlatformException {
      // Best-effort.
    } on MissingPluginException {
      // Best-effort.
    }
  }

  @override
  Future<void> syncCredentialIdentities(
    List<Map<String, dynamic>> records,
  ) async {
    try {
      await _channel.invokeMethod<void>('syncCredentialIdentities', {
        'records': records,
      });
    } on PlatformException {
      // Best-effort.
    } on MissingPluginException {
      // Best-effort.
    }
  }

  @override
  void registerOnDemandPasswordHandler(
    Future<String?> Function(String uuid)? handler, {
    Future<String?> Function(String uuid)? totpHandler,
    Future<Map<String, dynamic>?> Function(List<String> uuids)?
    totpBatchHandler,
    Future<Map<String, dynamic>?> Function(Map<String, dynamic> args)?
    createRecordHandler,
    Future<String?> Function({
      required String rpId,
      required String userName,
      required String userHandleB64u,
      required String clientDataHashB64u,
      String? recordUuid,
    })?
    passkeyRegisterHandler,
    Future<String?> Function({
      required String rpId,
      required String credentialIdB64u,
      required String clientDataHashB64u,
    })?
    passkeyAssertionHandler,
  }) {
    if (handler == null &&
        totpHandler == null &&
        totpBatchHandler == null &&
        createRecordHandler == null &&
        passkeyRegisterHandler == null &&
        passkeyAssertionHandler == null) {
      _channel.setMethodCallHandler(null);
      return;
    }
    _channel.setMethodCallHandler((call) async {
      final args = call.arguments;
      if (call.method == 'resolveMenuBarTotps' &&
          totpBatchHandler != null &&
          args is Map) {
        final rawUuids = args['uuids'];
        if (rawUuids is! List) return null;
        final uuids = rawUuids.whereType<String>().toList();
        return await totpBatchHandler(uuids);
      }
      if (call.method == 'createRecordFromMenuBar' &&
          createRecordHandler != null &&
          args is Map) {
        return await createRecordHandler(
          args.map((k, v) => MapEntry(k.toString(), v)),
        );
      }
      if (call.method == 'registerPasskeyFromExtension' &&
          passkeyRegisterHandler != null &&
          args is Map) {
        final rpId = (args['rpId'] as String?) ?? '';
        final userName = (args['userName'] as String?) ?? '';
        final userHandleB64u = (args['userHandleB64u'] as String?) ?? '';
        final clientDataHashB64u =
            (args['clientDataHashB64u'] as String?) ?? '';
        final recordUuid = args['recordUuid'] as String?;
        if (rpId.isEmpty || clientDataHashB64u.isEmpty) return null;
        return await passkeyRegisterHandler(
          rpId: rpId,
          userName: userName,
          userHandleB64u: userHandleB64u,
          clientDataHashB64u: clientDataHashB64u,
          recordUuid: recordUuid,
        );
      }
      if (call.method == 'authenticatePasskeyFromExtension' &&
          passkeyAssertionHandler != null &&
          args is Map) {
        final rpId = (args['rpId'] as String?) ?? '';
        final credentialIdB64u = (args['credentialIdB64u'] as String?) ?? '';
        final clientDataHashB64u =
            (args['clientDataHashB64u'] as String?) ?? '';
        if (rpId.isEmpty ||
            credentialIdB64u.isEmpty ||
            clientDataHashB64u.isEmpty) {
          return null;
        }
        return await passkeyAssertionHandler(
          rpId: rpId,
          credentialIdB64u: credentialIdB64u,
          clientDataHashB64u: clientDataHashB64u,
        );
      }
      final uuid = args is Map ? args['uuid'] as String? : null;
      if (uuid == null || uuid.isEmpty) return null;
      if (call.method == 'resolveCredentialPassword' && handler != null) {
        return await handler(uuid);
      }
      if (call.method == 'resolveCredentialTotp' && totpHandler != null) {
        return await totpHandler(uuid);
      }
      return null;
    });
  }
}

/// One browser's autofill mode: whether its forms reach NexxPass.
class BrowserAutofillMode {
  const BrowserAutofillMode({
    required this.packageName,
    required this.label,
    required this.usesAutofillService,
  });

  final String packageName;
  final String label;
  final bool usesAutofillService;
}
