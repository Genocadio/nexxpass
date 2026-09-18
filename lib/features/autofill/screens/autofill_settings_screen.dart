import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/autofill_providers.dart';

/// Settings screen for the Android Autofill integration (Task 4).
///
/// Two separate controls exist:
///  - **OS-level**: whether NexxPass is the system autofill provider. Only the
///    user can change this in Android Settings.
///  - **In-app**: whether NexxPass responds to fill requests at all. This
///    toggle is persisted natively and read by the AutofillService.
class AutofillSettingsScreen extends ConsumerStatefulWidget {
  const AutofillSettingsScreen({super.key});

  @override
  ConsumerState<AutofillSettingsScreen> createState() =>
      _AutofillSettingsScreenState();
}

class _AutofillSettingsScreenState extends ConsumerState<AutofillSettingsScreen> {
  @override
  void initState() {
    super.initState();
    Future.microtask(() => refreshAutofillState(ref));
  }

  Future<void> _setFillEnabled(bool enabled) async {
    final service = ref.read(autofillPlatformServiceProvider);
    ref.read(autofillFillEnabledProvider.notifier).state = enabled;
    try {
      await service.setFillEnabled(enabled);
    } catch (_) {
      // Best-effort — the toggle is persisted natively.
    }
  }

  Future<void> _openSettings() async {
    final service = ref.read(autofillPlatformServiceProvider);
    try {
      await service.openSettings();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open Android autofill settings.')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final activeSnapshot = ref.watch(autofillActiveProvider);
    final fillEnabled = ref.watch(autofillFillEnabledProvider);

    final active = switch (activeSnapshot) {
      AsyncData(:final value) => value,
      _ => false,
    };

    return Scaffold(
      appBar: AppBar(title: const Text('Autofill')),
      body: ListView(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Text(
              'Autofill lets NexxPass fill saved credentials into other '
              'apps and browsers. Filling always requires an unlocked vault.',
              style: theme.textTheme.bodyMedium,
            ),
          ),
          const Divider(),
          ListTile(
            leading: Icon(
              active ? Icons.tune_outlined : Icons.warning_amber_outlined,
              color: active ? null : theme.colorScheme.error,
            ),
            title: const Text('Autofill provider'),
            subtitle: Text(
              active
                  ? 'NexxPass is the active autofill provider.'
                  : 'Not active. Enable NexxPass in Android Settings.',
            ),
            trailing: switch (activeSnapshot) {
              AsyncLoading() => const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              _ => null,
            },
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: FilledButton.tonalIcon(
              icon: const Icon(Icons.settings_outlined),
              label: Text(active
                  ? 'Open Android autofill settings'
                  : 'Enable in Android Settings'),
              onPressed: _openSettings,
            ),
          ),
          const Divider(),
          SwitchListTile(
            secondary: const Icon(Icons.autorenew),
            title: const Text('Suggest credentials in other apps'),
            subtitle: const Text(
                'When off, NexxPass shows no autofill suggestions. The OS '
                'provider setting is unchanged.'),
            value: fillEnabled,
            onChanged: _setFillEnabled,
          ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.shield_outlined),
            title: const Text('How matching works'),
            subtitle: const Text(
                'Records match the site domain of the page being filled. '
                'Native apps without a URL fall back to all vault records. '
                'Cross-domain (phishing) matches are rejected.'),
            isThreeLine: true,
          ),
        ],
      ),
    );
  }
}