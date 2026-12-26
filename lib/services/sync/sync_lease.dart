import 'package:flutter/foundation.dart';

import '../../core/constants/settings_store.dart';

/// What the client does with the server's offline lease headers.
///
/// Every signed response carries `x-nexxpass-server-time` and
/// `x-nexxpass-lease-expires` (server time + 7 days). The lease token itself
/// is an HMAC under a server-only key that nothing checks later, so the
/// client keeps only the two times:
///
/// * **Clock correction.** Signed requests carry a timestamp the server
///   checks against its clock; a phone with a wrong clock would fail every
///   request. The offset to server time is applied to that timestamp.
/// * **Staleness, never a lock.** A password manager must work offline. When
///   the lease has run out (no contact with the server for 7 days), sync
///   settings say the vault may be missing changes and revocations from
///   other devices; nothing is locked or deleted.
abstract final class SyncLease {
  /// Offsets beyond this are ignored: a response that claims the clock is
  /// days off is more likely wrong than the device.
  static const int maxOffsetSeconds = 24 * 3600;

  /// Small differences are normal (latency, rounding) and left alone.
  static const int minOffsetSeconds = 30;

  static int _nowUnix() =>
      DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;

  /// Records a signed response's lease headers (values as sent, may be null).
  static void record({
    String? serverTime,
    String? leaseExpires,
    int? localNowUnix,
  }) {
    final now = localNowUnix ?? _nowUnix();
    final server = int.tryParse(serverTime ?? '');
    if (server != null) {
      final offset = server - now;
      SettingsStore.syncClockOffsetSeconds =
          offset.abs() < minOffsetSeconds || offset.abs() > maxOffsetSeconds
          ? 0
          : offset;
    }
    final expires = int.tryParse(leaseExpires ?? '');
    if (expires != null && (server == null || expires > server)) {
      SettingsStore.syncLeaseExpiresAt = expires;
    }
  }

  /// The timestamp a signed request should carry.
  static int signingTimestamp({int? localNowUnix}) =>
      (localNowUnix ?? _nowUnix()) + SettingsStore.syncClockOffsetSeconds;

  /// True once the last lease has run out (server time).
  static bool isExpired({int? localNowUnix}) {
    final expires = SettingsStore.syncLeaseExpiresAt;
    if (expires == null) return false;
    return signingTimestamp(localNowUnix: localNowUnix) > expires;
  }

  @visibleForTesting
  static void reset() {
    SettingsStore.syncLeaseExpiresAt = null;
    SettingsStore.syncClockOffsetSeconds = 0;
  }
}
