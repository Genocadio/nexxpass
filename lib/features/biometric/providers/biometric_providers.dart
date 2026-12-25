import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/settings_store.dart';
import '../../../services/vault_service.dart';
import '../biometric_unlock_service.dart';

/// The platform biometric prompt surface. Overridden in tests.
final biometricUnlockServiceProvider = Provider<BiometricUnlockService>(
  (ref) => const ChannelBiometricUnlockService(),
);

/// Whether a biometric enrolment exists (both a Keystore key and a
/// `biometric_meta` blob). Refreshed via [refreshBiometricStateProvider].
final biometricEnrolledProvider = StateProvider<bool>((ref) => false);

/// Whether the device can show a biometric prompt at all.
final biometricAvailableProvider = StateProvider<bool>((ref) => false);

/// Master-password re-verification interval in days (7/14/30, default 14).
final reverifyIntervalDaysProvider = StateProvider<int>((ref) => 14);

/// Whether the device credential (PIN/pattern) may gate the Keystore key in
/// place of a biometric. Default off; takes effect at next enrolment.
final pinFallbackEnabledProvider = StateProvider<bool>((ref) => false);

/// macOS: whether a paired Apple Watch may unlock the vault too. Opt-in;
/// fixed into the Keychain key, so changing it enrolls again.
final watchUnlockEnabledProvider = StateProvider<bool>(
  (ref) => SettingsStore.watchUnlock,
);

/// Re-evaluates device availability + enrolment state and persists the setting
/// providers. Call after app start and after any enrolment/removal.
Future<void> refreshBiometricState(WidgetRef ref) async {
  final service = ref.read(biometricUnlockServiceProvider);
  bool available = false;
  bool enrolled = false;
  try {
    available = await service.isAvailable();
  } catch (_) {}
  try {
    enrolled = await service.isEnrolled();
  } catch (_) {}
  ref.read(biometricAvailableProvider.notifier).state = available;
  ref.read(biometricEnrolledProvider.notifier).state = enrolled;

  // Reflect persisted Rust-side policy in the UI.
  // Only query the database if a vault session is active or a vault file
  // with a valid header already exists.  Opening the database on a fresh
  // install creates an empty SQLite file that tricks vaultExists() into
  // returning true, sending the user to the unlock screen instead of
  // onboarding.
  try {
    final vaultReady = VaultService.instance.isUnlocked();
    if (!vaultReady) {
      // Check file existence cheaply before touching the DB.
      final exists = await VaultService.instance.vaultExists();
      if (!exists) return;
    }
    final days = await VaultService.instance.reverificationIntervalDays();
    ref.read(reverifyIntervalDaysProvider.notifier).state = days;
    final pin = await VaultService.instance.pinFallbackEnabled();
    ref.read(pinFallbackEnabledProvider.notifier).state = pin;
  } catch (_) {}
}
