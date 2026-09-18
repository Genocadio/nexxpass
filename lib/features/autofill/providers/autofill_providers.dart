import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../autofill_platform_service.dart';

/// The platform autofill surface. Overridden in tests.
final autofillPlatformServiceProvider = Provider<AutofillPlatformService>(
  (ref) => AutofillPlatformService.instance,
);

/// Whether NexxPass is the device's active autofill provider. Refreshed via
/// [refreshAutofillState].
final autofillActiveProvider = FutureProvider<bool>(
  (ref) async => ref.watch(autofillPlatformServiceProvider).isActive(),
);

/// Whether in-app fill suggestions are enabled (persisted natively).
final autofillFillEnabledProvider = StateProvider<bool>((ref) => true);

/// Re-evaluates the device autofill status and the in-app fill toggle.
///
/// Call after app start and after the user returns from Android settings.
Future<void> refreshAutofillState(WidgetRef ref) async {
  final service = ref.read(autofillPlatformServiceProvider);
  try {
    final enabled = await service.isFillEnabled();
    ref.read(autofillFillEnabledProvider.notifier).state = enabled;
  } catch (_) {}
  ref.invalidate(autofillActiveProvider);
}