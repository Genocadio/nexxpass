import 'package:nexxpass/features/autofill/autofill_platform_service.dart';

/// A fake autofill platform service for widget tests.
class FakeAutofillPlatformService extends AutofillPlatformService {
  FakeAutofillPlatformService({
    this.active = true,
    this.fillEnabled = true,
    this.inlineSuggestions = true,
  });

  bool active;
  bool fillEnabled;

  /// Where suggestions appear: keyboard toolbar (true) or below the field.
  bool inlineSuggestions;
  int openSettingsCalls = 0;

  /// Persisted excluded Android package names.
  List<String> excludedPackages = <String>[];

  /// Simulated installed Android apps returned by [listInstalledApps].
  List<Map<String, String>> installedApps = <Map<String, String>>[];

  /// Captures "queued while locked" that [drainPendingSaves] hands back.
  final List<String> pendingSaves = <String>[];

  /// Captures re-queued through [addPendingSave] during the test.
  final List<String> requeuedSaves = <String>[];

  /// Whether the current activity was started to fulfil an autofill unlock.
  /// While true the auto-lock observer must suppress (and retry) its lock.
  bool autofillUnlock = false;

  /// Whether an autofill flow in another app is still live — the native
  /// flow window a fill request or cascade unlock opens.
  bool autofillFlowActive = false;

  @override
  Future<bool> isActive() async => active;

  @override
  Future<bool> isFillEnabled() async => fillEnabled;

  @override
  Future<void> setFillEnabled(bool enabled) async {
    fillEnabled = enabled;
  }

  bool saveOffers = true;

  List<BrowserAutofillMode> browsers = const [];
  final List<String> openedBrowsers = [];

  @override
  Future<List<BrowserAutofillMode>> browserAutofillStatus() async => browsers;

  @override
  Future<bool> openBrowserAutofillSettings(String packageName) async {
    openedBrowsers.add(packageName);
    return true;
  }

  @override
  Future<bool> isSaveOffersEnabled() async => saveOffers;

  @override
  Future<void> setSaveOffersEnabled(bool enabled) async {
    saveOffers = enabled;
  }

  @override
  Future<bool> isInlineSuggestions() async => inlineSuggestions;

  @override
  Future<void> setInlineSuggestions(bool enabled) async {
    inlineSuggestions = enabled;
  }

  @override
  Future<List<String>> getExcludedPackages() async =>
      List<String>.from(excludedPackages);

  @override
  Future<List<String>> setExcludedPackages(List<String> packages) async {
    excludedPackages =
        packages
            .map((p) => p.trim().toLowerCase())
            .where((p) => p.isNotEmpty)
            .toSet()
            .toList()
          ..sort();
    return List<String>.from(excludedPackages);
  }

  @override
  Future<List<Map<String, String>>> listInstalledApps() async =>
      List<Map<String, String>>.from(installedApps);

  @override
  Future<void> openSettings() async {
    openSettingsCalls++;
  }

  @override
  Future<List<String>> drainPendingSaves() async {
    final drained = List<String>.from(pendingSaves);
    pendingSaves.clear();
    return drained;
  }

  @override
  Future<void> addPendingSave(String json) async {
    requeuedSaves.add(json);
  }

  @override
  Future<bool> isAutofillUnlock() async => autofillUnlock;

  @override
  Future<bool> shouldSuppressAutoLock() async =>
      autofillUnlock || autofillFlowActive;

  @override
  Future<void> finishAutofillUnlock() async {}

  /// Last synced credential identity payloads (metadata-only).
  List<Map<String, dynamic>> syncedIdentities = const [];

  /// Registered on-demand password resolver callback.
  Future<String?> Function(String uuid)? onDemandPasswordHandler;

  /// Registered on-demand TOTP resolver callback.
  Future<String?> Function(String uuid)? onDemandTotpHandler;

  /// Registered on-demand Passkey registration ceremony callback.
  Future<String?> Function({
    required String rpId,
    required String userName,
    required String userHandleB64u,
    required String clientDataHashB64u,
    String? recordUuid,
  })?
  onDemandPasskeyRegisterHandler;

  /// Registered on-demand Passkey assertion ceremony callback.
  Future<String?> Function({
    required String rpId,
    required String credentialIdB64u,
    required String clientDataHashB64u,
  })?
  onDemandPasskeyAssertionHandler;

  @override
  Future<void> syncCredentialIdentities(
    List<Map<String, dynamic>> records,
  ) async {
    syncedIdentities = List<Map<String, dynamic>>.unmodifiable(records);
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
    onDemandPasswordHandler = handler;
    onDemandTotpHandler = totpHandler;
    onDemandPasskeyRegisterHandler = passkeyRegisterHandler;
    onDemandPasskeyAssertionHandler = passkeyAssertionHandler;
  }
}
