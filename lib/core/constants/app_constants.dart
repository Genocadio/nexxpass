/// Application-wide constants for NexxPass.
class AppConstants {
  AppConstants._();

  static const String appName = 'NexxPass';
  static const String appTagline = 'Your passwords, protected.';
  static const String coreVersionExpected = 'NexxPass Rust Core 0.1.0';

  // Security timeouts (in seconds)
  static const int defaultClipboardClearSeconds = 30;
  static const int defaultAutoLockSeconds = 300;
}
