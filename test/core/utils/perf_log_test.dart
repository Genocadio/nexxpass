import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/utils/perf_log.dart';

void main() {
  test('perfLog bypasses main() debugPrint no-op override', () {
    final originalDebugPrint = debugPrint;
    var overrideCalled = false;
    addTearDown(() => debugPrint = originalDebugPrint);

    // Mirror main() in profile/release builds where debugPrint is silenced.
    debugPrint = (String? message, {int? wrapWidth}) {
      overrideCalled = true;
    };

    // perfLog calls debugPrintSynchronously directly, so it must neither throw
    // nor route through the silenced debugPrint callback.
    expect(() => perfLog('unit test probe'), returnsNormally);
    expect(overrideCalled, isFalse);
  });
}
