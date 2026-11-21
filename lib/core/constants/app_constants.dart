/// Application-wide constants for NexxPass.
class AppConstants {
  AppConstants._();

  static const String appName = 'NexxPass';
  static const String appTagline = 'Your passwords, protected.';
  static const String coreVersionExpected = 'NexxPass Rust Core 0.1.0';

  // Security timeouts (in seconds)
  static const int defaultClipboardClearSeconds = 30;
  static const int defaultAutoLockSeconds = 300;

  // Browser Extension IDs & Store URLs (keep in sync with BrowserExtensionManager.swift)
  static const String chromeExtensionId = 'eekmfpjpmljkcaonbgkngdminlblkhog';
  static const String firefoxExtensionId = 'nexxpass@nexxserve.com';
  static const String chromeWebStoreUrl =
      'https://chromewebstore.google.com/detail/nexxpass/$chromeExtensionId';
  static const String firefoxAddonsUrl =
      'https://addons.mozilla.org/firefox/addon/nexxpass/';
  static const String browserExtensionDocsUrl =
      'https://pass.nexxserve.dev/docs/browser-extension';
}
