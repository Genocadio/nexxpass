import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/services/sync/android_background_sync.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/background_sync');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<String> calls;

  setUp(() {
    calls = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('the periodic job follows sync on/off, only on changes', () async {
    final bg = AndroidBackgroundSync(
      syncNow: () async => 'synced',
      channel: channel,
      isAndroid: true,
    );
    bg.setPeriodic(true);
    bg.setPeriodic(true);
    bg.setPeriodic(false);
    bg.syncSoon();
    await Future<void>.delayed(Duration.zero);
    expect(calls, ['schedulePeriodic', 'cancelAll', 'syncSoon']);
  });

  test('a job asking to sync gets the engine answer', () async {
    var asked = 0;
    final bg = AndroidBackgroundSync(
      syncNow: () async {
        asked++;
        return 'skipped';
      },
      channel: channel,
      isAndroid: true,
    )..attach();
    final reply = await messenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(const MethodCall('syncNow')),
      (_) {},
    );
    expect(asked, 1);
    expect(const StandardMethodCodec().decodeEnvelope(reply!), 'skipped');
    bg.setPeriodic(false);
  });

  test('does nothing off Android', () async {
    final bg = AndroidBackgroundSync(
      syncNow: () async => 'synced',
      channel: channel,
      isAndroid: false,
    );
    bg.setPeriodic(true);
    bg.syncSoon();
    await Future<void>.delayed(Duration.zero);
    expect(calls, isEmpty);
  });
}
