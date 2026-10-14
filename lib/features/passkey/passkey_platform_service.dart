import 'package:flutter/services.dart';

/// Method channel shared with the Kotlin passkey plumbing
/// (`MainActivity`'s passkey channel handler and
/// `PasskeyCompletionManager`).
///
/// Kotlin → Dart: `onPasskeyRequest` (invoked by `MainActivity` when the
/// credential-provider trampoline delivered a ceremony; carries `flow`,
/// `requestJson`, `origin`, `rpId`, `callingPackage`, and — for
/// `get_assertion` — `credentialId`).
///
/// Dart → Kotlin: the four completion methods below. Each one ends the
/// ceremony by handing the response (or a typed cancellation) to the
/// credential framework via the activity result the trampoline promised.
const MethodChannel kPasskeyChannel = MethodChannel(
  'com.nexxserve.nexxpass/passkey',
);

/// Thin wrapper over [kPasskeyChannel] for the Dart → Kotlin completions.
///
/// Production uses the real channel; tests substitute a fake via the
/// ceremony controller's injectable platform service.
abstract class PasskeyPlatformService {
  const PasskeyPlatformService();

  /// Answer the begin-get with the credential entries Flutter discovered
  /// after unlock. Each entry is `{credentialId, title, username}`.
  Future<void> completeGetEntries(List<Map<String, Object?>> entries);

  /// Hand the relying party its signed `PublicKeyCredential` JSON.
  Future<void> completeGetAssertion(String responseJson);

  /// Hand the relying party the new credential's `PublicKeyCredential` JSON.
  Future<void> completeCreate(String responseJson);

  /// Report a user cancellation (or an unrecoverable error) so the waiting
  /// relying party sees a clean cancel instead of hanging until its timeout.
  Future<void> cancel();
}

/// Channel-backed implementation for Android.
class ChannelPasskeyPlatformService extends PasskeyPlatformService {
  const ChannelPasskeyPlatformService();

  @override
  Future<void> completeGetEntries(List<Map<String, Object?>> entries) =>
      kPasskeyChannel.invokeMethod('completeGetEntries', {'entries': entries});

  @override
  Future<void> completeGetAssertion(String responseJson) =>
      kPasskeyChannel.invokeMethod('completeGetAssertion', {
        'responseJson': responseJson,
      });

  @override
  Future<void> completeCreate(String responseJson) =>
      kPasskeyChannel.invokeMethod('completeCreate', {
        'responseJson': responseJson,
      });

  @override
  Future<void> cancel() => kPasskeyChannel.invokeMethod('cancelPasskey');
}
