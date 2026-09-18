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

  /// Opens the Android-autofill settings so the user can pick NexxPass as the
  /// system autofill provider.
  Future<void> openSettings();
}

/// Production implementation backed by the `com.nexxserve.nexxpass/autofill_host`
/// channel hosted by [MainActivity].
class ChannelAutofillPlatformService extends AutofillPlatformService {
  const ChannelAutofillPlatformService();

  static const MethodChannel _channel =
      MethodChannel('com.nexxserve.nexxpass/autofill_host');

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
  Future<void> openSettings() async {
    try {
      await _channel.invokeMethod<void>('openSettings');
    } on PlatformException {
      // Best-effort.
    } on MissingPluginException {
      // Best-effort.
    }
  }
}