import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/services/sync/sync_lease.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SettingsStore.init();
    SyncLease.reset();
  });

  test('a wrong device clock is corrected for signing', () {
    SyncLease.record(serverTime: '10000', localNowUnix: 9000);
    expect(SettingsStore.syncClockOffsetSeconds, 1000);
    expect(SyncLease.signingTimestamp(localNowUnix: 9500), 10500);
  });

  test('small or absurd differences are left alone', () {
    SyncLease.record(serverTime: '10010', localNowUnix: 10000);
    expect(SettingsStore.syncClockOffsetSeconds, 0);
    SyncLease.record(serverTime: '${10000 + 3 * 86400}', localNowUnix: 10000);
    expect(SettingsStore.syncClockOffsetSeconds, 0);
    SyncLease.record(serverTime: 'garbage', localNowUnix: 10000);
    expect(SettingsStore.syncClockOffsetSeconds, 0);
  });

  test('the lease expires seven days after the last contact', () {
    const sent = 1000000;
    SyncLease.record(
      serverTime: '$sent',
      leaseExpires: '${sent + 604800}',
      localNowUnix: sent,
    );
    expect(SyncLease.isExpired(localNowUnix: sent + 604800 - 1), isFalse);
    expect(SyncLease.isExpired(localNowUnix: sent + 604800 + 1), isTrue);
  });

  test('no lease yet means not expired', () {
    expect(SyncLease.isExpired(), isFalse);
  });
}
