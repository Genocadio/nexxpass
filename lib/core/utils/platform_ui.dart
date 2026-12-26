import 'package:flutter/foundation.dart';

/// Which interface to draw.
///
/// Read from the target platform, not `dart:io`'s `Platform`: in the app the
/// two agree, but under `flutter test` the target is what the test asks for
/// (Android by default, macOS with a `TargetPlatformVariant`) while `Platform`
/// is whatever machine runs the tests. Layout decisions go through here;
/// code that needs the real OS (files, native calls, window setup) keeps
/// `Platform`.
bool get isMacOSUi => !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

/// A desktop interface: macOS, Windows or Linux.
bool get isDesktopUi =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.linux);
