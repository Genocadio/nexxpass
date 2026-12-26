import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';

import '../../../services/vault_service.dart';
import '../../../widgets/ambient_auth_backdrop.dart';
import '../../../widgets/app_logo.dart';
import '../../../widgets/desktop_title_bar.dart';
import '../../../widgets/macos_ui_ref_kit.dart';
import '../../../app/tokens.dart';
import '../../../widgets/rounded_spinner.dart';

/// Onboarding screen — shown on first launch or when no vault exists.
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  bool _checking = true;
  bool _createSelected = true;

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
    final isDark = theme.brightness == Brightness.dark;
    final isMacOS = !kIsWeb && theme.platform == TargetPlatform.macOS;
    final scaffoldBg = isDark ? AppPalette.canvasDark : AppPalette.canvasLight;

    if (_checking) {
      return Scaffold(
        backgroundColor: scaffoldBg,
        extendBodyBehindAppBar: true,
        appBar: const DesktopTitleBar(title: 'NexxPass', transparent: true),
        body: Stack(
          fit: StackFit.expand,
          children: [
            AmbientAuthBackdrop(isDark: isDark),
            const Center(child: RoundedSpinner()),
          ],
        ),
      );
    }

    if (isMacOS) {
      final accent = MacosUiTokens.accentOf(context);
      return Scaffold(
        backgroundColor: scaffoldBg,
        extendBodyBehindAppBar: true,
        appBar: const DesktopTitleBar(title: 'NexxPass', transparent: true),
        body: Stack(
          fit: StackFit.expand,
          children: [
            AmbientAuthBackdrop(isDark: isDark),
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 16,
                ),
                child: Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.center,
                    child: SizedBox(
                      width: 500,
                      child: FrostedAuthCard(
                        maxWidth: 500,
                        padding: const EdgeInsets.fromLTRB(30, 26, 30, 26),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const MacosStepProgressBar(
                              currentStep: 1,
                              totalSteps: 3,
                            ),
                            const SizedBox(height: 18),
                            Row(
                              children: [
                                const AppLogo(size: 36),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Text(
                                    'Welcome to NexxPass',
                                    style: theme.textTheme.headlineSmall
                                        ?.copyWith(
                                          fontWeight: FontWeight.w700,
                                          letterSpacing: -0.4,
                                        ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Your passwords, protected. Start fresh on this Mac, or connect to a vault you already use.',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                                fontSize: 13.5,
                              ),
                            ),
                            const SizedBox(height: 22),
                            MacosSelectionCard(
                              icon: Icons.add_rounded,
                              title: 'New Account',
                              subtitle:
                                  'Set a master password and start a new vault',
                              selected: _createSelected,
                              onTap: () =>
                                  setState(() => _createSelected = true),
                            ),
                            const SizedBox(height: 12),
                            MacosSelectionCard(
                              icon: Icons.cloud_outlined,
                              title: 'Existing Account',
                              subtitle: 'Pair with another device or import a recovery file',
                              selected: !_createSelected,
                              onTap: () =>
                                  setState(() => _createSelected = false),
                            ),
                            const SizedBox(height: 22),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                FilledButton(
                                  onPressed: () => context.push(
                                    _createSelected
                                        ? '/create-vault'
                                        : '/link-account',
                                  ),
                                  style: FilledButton.styleFrom(
                                    backgroundColor: accent,
                                    foregroundColor: AppPalette.on(accent),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 26,
                                      vertical: 14,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(
                                        AppRadius.sm,
                                      ),
                                    ),
                                  ),
                                  child: const Text(
                                    'Continue',
                                    style: TextStyle(
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    final logoHalo = Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        borderRadius: AppRadius.radiusSm,
        color: isDark
            ? Colors.white.withValues(alpha: 0.04)
            : theme.colorScheme.primary.withValues(alpha: 0.05),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.12)
              : theme.colorScheme.primary.withValues(alpha: 0.14),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: (isDark ? AppPalette.inkDark : theme.colorScheme.primary)
                .withValues(alpha: isDark ? 0.18 : 0.10),
            blurRadius: 24,
            spreadRadius: 1,
          ),
        ],
      ),
      child: const AppLogo(size: 68),
    );

    final cardContent = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        logoHalo,
        const SizedBox(height: 18),
        Text(
          'NexxPass',
          textAlign: TextAlign.center,
          style: theme.textTheme.headlineMedium?.copyWith(
            fontWeight: FontWeight.w700,
            letterSpacing: -0.4,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'Your passwords, protected.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            fontSize: 13,
            fontWeight: FontWeight.w500,
            color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.88),
          ),
        ),
        const SizedBox(height: 18),
        Text(
          'NexxPass stores your passwords locally, '
          'encrypted with a master password that only you '
          'know. No cloud. No accounts. No tracking.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            height: 1.5,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 28),
        FilledButton(
          onPressed: () => context.push('/create-vault'),
          style: FilledButton.styleFrom(
            minimumSize: const Size(double.infinity, 50),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.lg),
            ),
          ),
          child: const Text(
            'New Account',
            style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600),
          ),
        ),
        const SizedBox(height: 12),
        OutlinedButton(
          onPressed: () => context.push('/link-account'),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(double.infinity, 50),
            side: BorderSide(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.16)
                  : Colors.black.withValues(alpha: 0.14),
            ),
            backgroundColor: isDark
                ? Colors.white.withValues(alpha: 0.04)
                : Colors.white.withValues(alpha: 0.65),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.lg),
            ),
          ),
          child: const Text(
            'Existing Account',
            style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600),
          ),
        ),
      ],
    );

    return Scaffold(
      backgroundColor: scaffoldBg,
      extendBodyBehindAppBar: true,
      appBar: const DesktopTitleBar(title: 'NexxPass', transparent: true),
      body: Stack(
        fit: StackFit.expand,
        children: [
          AmbientAuthBackdrop(isDark: isDark),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.center,
                  child: SizedBox(
                    width: 400,
                    child: FrostedAuthCard(
                      maxWidth: 400,
                      padding: const EdgeInsets.fromLTRB(26, 32, 26, 28),
                      child: cardContent,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
