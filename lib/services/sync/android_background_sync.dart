import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Dart side of Android background sync (`sync/BackgroundSync.kt`).
///
/// WorkManager jobs wake this still-running app and call `syncNow`; the
/// answer is "synced", "skipped" (vault locked or sync off: nothing can be
/// done without the keys) or "failed" (the job retries with backoff).
class AndroidBackgroundSync {
  AndroidBackgroundSync({
    required Future<String> Function() syncNow,
    MethodChannel? channel,
    bool? isAndroid,
  }) : _syncNow = syncNow,
       _channel =
           channel ??
           const MethodChannel('com.nexxserve.nexxpass/background_sync'),
       _enabled = isAndroid ?? (!kIsWeb && Platform.isAndroid);

  final Future<String> Function() _syncNow;
  final MethodChannel _channel;
  final bool _enabled;
  bool? _periodicScheduled;

  void attach() {
    if (!_enabled) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'syncNow') return _syncNow();
      throw MissingPluginException(call.method);
    });
  }

  /// Keeps the periodic job in step with whether sync is on. Cheap to call
  /// after every sync: only a change reaches the platform.
  void setPeriodic(bool on) {
    if (!_enabled || _periodicScheduled == on) return;
    _periodicScheduled = on;
    unawaited(
      _channel
          .invokeMethod<void>(on ? 'schedulePeriodic' : 'cancelAll')
          .catchError((Object e) {
            _periodicScheduled = null;
            debugPrint('[BackgroundSync] $e');
          }),
    );
  }

  /// The app is going to the background with edits still queued.
  void syncSoon() {
    if (!_enabled) return;
    unawaited(
      _channel
          .invokeMethod<void>('syncSoon')
          .catchError((Object e) => debugPrint('[BackgroundSync] $e')),
    );
  }
}
