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

  /// Whether suggestions ride the keyboard's inline suggestion strip
  /// (Android 11+ `InlinePresentation`) instead of only the dropdown below
  /// the form field.
  Future<bool> isInlineSuggestions();

  /// Sets where autofill suggestions appear: the keyboard toolbar (`true`)
  /// or a dropdown list below the form field (`false`).
  Future<void> setInlineSuggestions(bool enabled);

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
      return await _channel.invokeMethod<bool>('isActive') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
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
}
