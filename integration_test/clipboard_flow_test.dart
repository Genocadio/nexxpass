import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:nexxpass/services/platform_service.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Sensitive clipboard write and automatic wipe on device',
      (WidgetTester tester) async {
    const testSecret = 'SuperSecretDevicePassword456!';

    // 1. Write sensitive clip with 2000ms timeout
    await PlatformService.writeSensitiveClipboard(testSecret, timeoutMs: 2000);

    // 2. Verify clipboard holds the secret
    var data = await Clipboard.getData(Clipboard.kTextPlain);
    expect(data?.text, equals(testSecret));

    // 3. Wait for the timeout to elapse (in-process handler + AlarmManager)
    await Future<void>.delayed(const Duration(milliseconds: 2600));

    // 4. Verify clipboard has been cleared
    data = await Clipboard.getData(Clipboard.kTextPlain);
    expect(data?.text == null || data!.text!.isEmpty, isTrue);

    // 5. Test manual clearSensitiveClipboard
    await PlatformService.writeSensitiveClipboard('ManualSecret789');
    data = await Clipboard.getData(Clipboard.kTextPlain);
    expect(data?.text, equals('ManualSecret789'));

    await PlatformService.clearSensitiveClipboard();
    data = await Clipboard.getData(Clipboard.kTextPlain);
    expect(data?.text == null || data!.text!.isEmpty, isTrue);
  });
}
