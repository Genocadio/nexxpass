import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../services/vault_service.dart';

/// Onboarding screen — shown on first launch or when no vault exists.
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  bool _checking = true;

  @override
  void initState() {
    super.initState();
    _checkVault();
  }

  Future<void> _checkVault() async {
    try {
      final exists = await VaultService.instance.vaultExists().timeout(
        const Duration(seconds: 2),
      );
      if (!mounted) return;
      if (exists) {
        context.go('/unlock');
      } else {
        setState(() => _checking = false);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _checking = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (_checking) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(32, 48, 32, 96),
          child: LayoutBuilder(
            builder: (context, constraints) {
              // The content cannot shrink, so when the window is short —
              // split screen, a small freeform window, a large display-size
              // setting — it has to scroll instead of painting stripes over
              // whatever fell off the bottom. The `minHeight` keeps the
              // column filling the window when there *is* room.
              //
              // No `Spacer`s: a scroll view hands its child unbounded
              // height, where a flex child is an error. The two zero-height
              // stand-ins below are what `spaceBetween` divides the free
              // space around — three gaps of a third each, giving the
              // original 1 : 2 split between the top, the two halves around
              // the stand-in, and the button pinned to the bottom. When the
              // window is too short there is no free space and they collapse
              // to nothing, leaving the content to scroll.
              return SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: constraints.maxHeight),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const SizedBox.shrink(),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.shield_outlined,
                            size: 72,
                            color: theme.colorScheme.primary,
                          ),
                          const SizedBox(height: 24),
                          Text(
                            'NexxPass',
                            style: theme.textTheme.displaySmall?.copyWith(
                              fontWeight: FontWeight.bold,
                              color: theme.colorScheme.primary,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            'Your passwords, protected.',
                            style: theme.textTheme.titleLarge?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 24),
                          Text(
                            'NexxPass stores your passwords locally, '
                            'encrypted with a master password that only you '
                            'know. No cloud. No accounts. No tracking.',
                            style: theme.textTheme.bodyLarge,
                          ),
                        ],
                      ),
                      const SizedBox.shrink(),
                      Column(
                        children: [
                          FilledButton(
                            onPressed: () => context.go('/create-vault'),
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(double.infinity, 52),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            child: const Text(
                              'New Account',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          OutlinedButton(
                            onPressed: () => context.go('/link-account'),
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(double.infinity, 52),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            child: const Text(
                              'Existing Account',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
