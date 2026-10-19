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

  @override
  Future<bool> isInlineSuggestions() async => inlineSuggestions;

  @override
  Future<void> setInlineSuggestions(bool enabled) async {
    inlineSuggestions = enabled;
  }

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
}