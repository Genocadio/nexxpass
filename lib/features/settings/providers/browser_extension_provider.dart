import 'dart:io';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/settings_store.dart';
import '../../../services/platform_service.dart';
import '../screens/browser_extension_settings_screen.dart';

/// Settings notifier for browser extension configuration
class BrowserExtensionNotifier extends StateNotifier<BrowserExtensionState> {
  BrowserExtensionNotifier() : super(BrowserExtensionState.initial());

  /// Enable or disable browser extension support
  Future<void> setBrowserExtensionEnabled(bool enabled) async {
    if (!Platform.isMacOS) return;

    try {
      await PlatformService.setBrowserExtensionEnabled(enabled);
      SettingsStore.browserExtensionEnabled = enabled;
      state = state.copyWith(isEnabled: enabled);
    } catch (e) {
      state = state.copyWith(error: e.toString());
      rethrow;
    }
  }

  /// Refresh the list of connected browsers
  Future<void> refreshConnectedBrowsers() async {
    if (!Platform.isMacOS) return;

    state = state.copyWith(isLoading: true);
    try {
      final browserData = await PlatformService.getConnectedBrowsers();
      final browsers = browserData
          .map((data) => ConnectedBrowser.fromJson(data))
          .toList();

      state = state.copyWith(
        connectedBrowsers: browsers,
        isLoading: false,
        error: null,
      );
    } catch (e) {
      state = state.copyWith(
        isLoading: false,
        error: e.toString(),
      );
    }
  }

  /// Check native messaging host status
  Future<void> checkNativeHostStatus() async {
    if (!Platform.isMacOS) return;

    try {
      final isInstalled = await PlatformService.checkNativeMessagingHostStatus();
      state = state.copyWith(nativeHostInstalled: isInstalled);
    } catch (e) {
      state = state.copyWith(error: e.toString());
    }
  }

  /// Revoke access for a browser
  Future<void> revokeBrowserAccess(String extensionId) async {
    if (!Platform.isMacOS) return;

    try {
      await PlatformService.revokeBrowserAccess(extensionId);
      await refreshConnectedBrowsers();
    } catch (e) {
      state = state.copyWith(error: e.toString());
      rethrow;
    }
  }
}

/// State for browser extension settings
class BrowserExtensionState {
  final bool? isEnabled;
  final bool nativeHostInstalled;
  final List<ConnectedBrowser> connectedBrowsers;
  final bool isLoading;
  final String? error;

  BrowserExtensionState({
    required this.isEnabled,
    required this.nativeHostInstalled,
    required this.connectedBrowsers,
    required this.isLoading,
    this.error,
  });

  factory BrowserExtensionState.initial() {
    return BrowserExtensionState(
      isEnabled: SettingsStore.browserExtensionEnabled,
      nativeHostInstalled: false,
      connectedBrowsers: [],
      isLoading: false,
      error: null,
    );
  }

  BrowserExtensionState copyWith({
    bool? isEnabled,
    bool? nativeHostInstalled,
    List<ConnectedBrowser>? connectedBrowsers,
    bool? isLoading,
    String? error,
  }) {
    return BrowserExtensionState(
      isEnabled: isEnabled ?? this.isEnabled,
      nativeHostInstalled: nativeHostInstalled ?? this.nativeHostInstalled,
      connectedBrowsers: connectedBrowsers ?? this.connectedBrowsers,
      isLoading: isLoading ?? this.isLoading,
      error: error,
    );
  }
}

/// Provider for browser extension settings
final browserExtensionProvider =
    StateNotifierProvider<BrowserExtensionNotifier, BrowserExtensionState>(
      (ref) => BrowserExtensionNotifier(),
    );

/// Provider for connected browsers list
final connectedBrowsersProvider = FutureProvider<List<ConnectedBrowser>>(
  (ref) async {
    if (!Platform.isMacOS) return [];

    try {
      final browserData = await PlatformService.getConnectedBrowsers();
      return browserData
          .map((data) => ConnectedBrowser.fromJson(data))
          .toList();
    } catch (e) {
      return [];
    }
  },
);

/// Provider for native host status
final nativeHostStatusProvider = FutureProvider<bool>(
  (ref) async {
    if (!Platform.isMacOS) return false;

    try {
      return await PlatformService.checkNativeMessagingHostStatus();
    } catch (e) {
      return false;
    }
  },
);
