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

/// Installed Chromium browsers and whether their forms reach NexxPass.
final browserAutofillStatusProvider = FutureProvider<List<BrowserAutofillMode>>(
  (ref) async =>
      ref.watch(autofillPlatformServiceProvider).browserAutofillStatus(),
);

/// Whether in-app fill suggestions are enabled (persisted natively).
final autofillFillEnabledProvider = StateProvider<bool>((ref) => true);

/// Where suggestions appear: `true` = the keyboard toolbar (inline chips),
/// `false` = a dropdown list below the form field (persisted natively and
/// read by the AutofillService).
final autofillInlineSuggestionsProvider = StateProvider<bool>((ref) => true);

/// Whether a filled-in form offers to save what was typed.
final autofillSaveOffersProvider = StateProvider<bool>((ref) => true);

/// User-managed Android package names excluded from autofill & save prompts.
final autofillExcludedPackagesProvider = StateProvider<List<String>>(
  (ref) => const <String>[],
);

/// Re-evaluates the device autofill status, the in-app fill toggle and the
/// suggestion style.
///
/// Call after app start and after the user returns from Android settings.
Future<void> refreshAutofillState(WidgetRef ref) async {
  final service = ref.read(autofillPlatformServiceProvider);
  try {
    final enabled = await service.isFillEnabled();
    ref.read(autofillFillEnabledProvider.notifier).state = enabled;
  } catch (_) {}
  try {
    final inline = await service.isInlineSuggestions();
    ref.read(autofillInlineSuggestionsProvider.notifier).state = inline;
  } catch (_) {}
  try {
    final save = await service.isSaveOffersEnabled();
    ref.read(autofillSaveOffersProvider.notifier).state = save;
  } catch (_) {}
  try {
    final excluded = await service.getExcludedPackages();
    ref.read(autofillExcludedPackagesProvider.notifier).state = excluded;
  } catch (_) {}
  try {
    ref.invalidate(browserAutofillStatusProvider);
  } catch (_) {}
  try {
    ref.invalidate(autofillActiveProvider);
  } catch (_) {
    // The calling screen was disposed while we were probing — the status is
    // refreshed again on the next visit.
  }
}
