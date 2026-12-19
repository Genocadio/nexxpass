import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';

import '../../../services/vault_service.dart';
import '../../../widgets/ambient_auth_backdrop.dart';
import '../../../widgets/app_logo.dart';
import '../../../widgets/desktop_title_bar.dart';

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
    final isDark = theme.brightness == Brightness.dark;
    final scaffoldBg =
        isDark ? const Color(0xFF0B0C12) : const Color(0xFFF7F8FC);

    if (_checking) {
      return Scaffold(
        backgroundColor: scaffoldBg,
        extendBodyBehindAppBar: true,
        appBar: const DesktopTitleBar(title: 'NexxPass', transparent: true),
        body: Stack(
          fit: StackFit.expand,
          children: [
            AmbientAuthBackdrop(isDark: isDark),
            const Center(child: CircularProgressIndicator()),
          ],
        ),
      );
    }

    final logoHalo = Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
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
            color: (isDark
                    ? const Color(0xFF6366F1)
                    : theme.colorScheme.primary)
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
              borderRadius: BorderRadius.circular(24),
            ),
          ),
          child: const Text(
            'New Account',
            style: TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w600,
            ),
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
              borderRadius: BorderRadius.circular(24),
            ),
          ),
          child: const Text(
            'Existing Account',
            style: TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w600,
            ),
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
