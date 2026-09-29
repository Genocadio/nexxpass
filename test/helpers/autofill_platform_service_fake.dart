import 'package:nexxpass/features/autofill/autofill_platform_service.dart';

/// A fake autofill platform service for widget tests.
class FakeAutofillPlatformService extends AutofillPlatformService {
  FakeAutofillPlatformService({
    this.active = true,
    this.fillEnabled = true,
  });

  bool active;
  bool fillEnabled;
  int openSettingsCalls = 0;

  @override
  Future<bool> isActive() async => active;

  @override
  Future<bool> isFillEnabled() async => fillEnabled;

  @override
  Future<void> setFillEnabled(bool enabled) async {
    fillEnabled = enabled;
  }

  @override
  Future<void> openSettings() async {
    openSettingsCalls++;
  }

  @override
  Future<List<String>> drainPendingSaves() async => const <String>[];

  @override
  Future<bool> isAutofillUnlock() async => false;

  @override
  Future<void> finishAutofillUnlock() async {}
}