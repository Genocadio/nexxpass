import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Clipboard auto-clear timeout in seconds (minimum 10, default 30).
final clipboardTimeoutProvider = StateProvider<int>((ref) => 30);

/// Auto-lock inactivity timeout in seconds (default 120 = 2 min).
final autoLockTimeoutProvider = StateProvider<int>((ref) => 120);

/// Whether FLAG_SECURE is enabled (blocks screenshots). Default: ON.
final flagSecureEnabledProvider = StateProvider<bool>((ref) => true);
