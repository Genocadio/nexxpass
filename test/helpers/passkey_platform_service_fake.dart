import 'package:nexxpass/features/passkey/passkey_platform_service.dart';

/// Records passkey completions instead of invoking the platform channel.
///
/// Mirrors the four Dart → Kotlin completion methods so ceremony tests can
/// assert exactly what would have been handed back to the credential
/// framework.
class FakePasskeyPlatformService extends PasskeyPlatformService {
  /// Number of [cancel] calls (failed or superseded ceremonies).
  int cancelCount = 0;

  /// Entries last handed to [completeGetEntries] (unlock relay).
  List<Map<String, Object?>>? lastEntries;

  /// Response JSON last handed to [completeGetAssertion].
  String? lastAssertion;

  /// Response JSON last handed to [completeCreate].
  String? lastCreate;

  @override
  Future<void> completeGetEntries(List<Map<String, Object?>> entries) async {
    lastEntries = entries;
  }

  @override
  Future<void> completeGetAssertion(String responseJson) async {
    lastAssertion = responseJson;
  }

  @override
  Future<void> completeCreate(String responseJson) async {
    lastCreate = responseJson;
  }

  @override
  Future<void> cancel() async {
    cancelCount++;
  }
}
