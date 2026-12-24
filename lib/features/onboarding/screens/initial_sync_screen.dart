import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../services/sync/sync_engine.dart';
import '../../../services/vault_service.dart';
import '../../../widgets/ambient_auth_backdrop.dart';
import '../../../widgets/app_logo.dart';
import '../../../widgets/desktop_title_bar.dart';
import '../../vault/providers/vault_provider.dart';
import '../../../app/tokens.dart';
import '../../../widgets/rounded_orbit_painter.dart';

/// Shown right after linking an existing account (via Pairing QR, Recovery QR,
/// or `.nxprec` file) so the first full sync completes before entering the
/// vault home screen instead of flashing an empty vault.
class InitialSyncScreen extends ConsumerStatefulWidget {
  /// Optional override for tests so sync completion/failure can be exercised
  /// without touching the network.
  @visibleForTesting
  final Future<SyncState> Function()? syncRunner;

  const InitialSyncScreen({super.key, this.syncRunner});

  @override
  ConsumerState<InitialSyncScreen> createState() => _InitialSyncScreenState();
}

class _InitialSyncScreenState extends ConsumerState<InitialSyncScreen>
    with TickerProviderStateMixin {
  late final AnimationController _spinController;
  late final AnimationController _breathController;

  bool _syncing = true;
  bool _completed = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _spinController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    )..repeat();
    _breathController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    )..repeat(reverse: true);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_runInitialSync());
    });
  }

  @override
  void dispose() {
    _spinController.dispose();
    _breathController.dispose();
    super.dispose();
  }

  Future<SyncState> _defaultSyncRunner() async {
    final engine = SyncEngine.instance;
    if (engine.currentState == SyncState.syncing) {
      await _waitForSyncToSettle(engine);
    } else {
      await engine.triggerSync(silent: false);
    }
    return engine.currentState;
  }

  Future<void> _waitForSyncToSettle(SyncEngine engine) {
    if (engine.currentState != SyncState.syncing) {
      return Future<void>.value();
    }
    final completer = Completer<void>();
    late VoidCallback listener;
    listener = () {
      if (engine.currentState != SyncState.syncing && !completer.isCompleted) {
        engine.stateNotifier.removeListener(listener);
        completer.complete();
      }
    };
    engine.stateNotifier.addListener(listener);
    return completer.future.timeout(
      const Duration(minutes: 3),
      onTimeout: () {
        engine.stateNotifier.removeListener(listener);
      },
    );
  }

  Future<void> _runInitialSync() async {
    if (!mounted) return;
    setState(() {
      _syncing = true;
      _completed = false;
      _errorMessage = null;
    });
    if (!_spinController.isAnimating) {
      _spinController.repeat();
    }

    try {
      final finalState = widget.syncRunner != null
          ? await widget.syncRunner!()
          : await _defaultSyncRunner();

      if (!mounted) return;

      if (finalState == SyncState.error || finalState == SyncState.offline) {
        _spinController.stop();
        setState(() {
          _syncing = false;
          _errorMessage = finalState == SyncState.offline
              ? 'You appear to be offline. Connect to the internet to finish syncing your vault.'
              : 'Could not finish syncing right now. You can retry or open your vault.';
        });
        return;
      }

      // Preload records so VaultHome opens already populated.
      try {
        final records = await VaultService.instance.listRecords();
        if (mounted) {
          ref.read(recordsProvider.notifier).state = records;
        }
      } catch (_) {
        // Best-effort preload; VaultHome will also refresh on mount.
      }

      if (!mounted) return;
      _spinController.stop();
      setState(() {
        _syncing = false;
        _completed = true;
      });

      await Future<void>.delayed(const Duration(milliseconds: 350));
      if (mounted) {
        context.go('/vault');
      }
    } catch (_) {
      if (!mounted) return;
      _spinController.stop();
      setState(() {
        _syncing = false;
        _errorMessage = 'Could not finish syncing right now. You can retry or open your vault.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final scaffoldBg = isDark ? AppPalette.canvasDark : AppPalette.canvasLight;
    final accentColor = _completed
        ? AppColors.success
        : _errorMessage != null
        ? theme.colorScheme.error
        : theme.colorScheme.primary;

    final title = _completed
        ? 'Vault ready'
        : _errorMessage != null
        ? 'Sync paused'
        : 'Syncing your vault';

    final subtitle = _completed
        ? 'Your encrypted passwords are ready.'
        : _errorMessage ??
              'Securely restoring your encrypted passwords and folders…';

    return Scaffold(
      backgroundColor: scaffoldBg,
      extendBodyBehindAppBar: true,
      appBar: const DesktopTitleBar(title: 'NexxPass', transparent: true),
      body: Stack(
        fit: StackFit.expand,
        children: [
          AmbientAuthBackdrop(isDark: isDark),
          SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 24,
                ),
                child: FrostedAuthCard(
                  maxWidth: 400,
                  borderColor: _completed
                      ? AppColors.success.withValues(alpha: 0.55)
                      : null,
                  padding: const EdgeInsets.fromLTRB(26, 34, 26, 30),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      _AnimatedSyncHalo(
                        isDark: isDark,
                        syncing: _syncing,
                        completed: _completed,
                        accentColor: accentColor,
                        spinAnimation: _spinController,
                        breathAnimation: _breathController,
                      ),
                      const SizedBox(height: 22),
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 220),
                        child: Text(
                          title,
                          key: ValueKey(title),
                          textAlign: TextAlign.center,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.35,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 220),
                        child: Text(
                          subtitle,
                          key: ValueKey(subtitle),
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontSize: 13.5,
                            height: 1.45,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      const SizedBox(height: 26),
                      if (_syncing) ...[
                        ClipRRect(
                          borderRadius: BorderRadius.circular(AppRadius.sm),
                          child: LinearProgressIndicator(
                            minHeight: 6,
                            backgroundColor: isDark
                                ? Colors.white.withValues(alpha: 0.10)
                                : Colors.black.withValues(alpha: 0.08),
                            valueColor: AlwaysStoppedAnimation<Color>(
                              theme.colorScheme.primary,
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          'End-to-end encrypted',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant
                                .withValues(alpha: 0.7),
                            letterSpacing: 0.3,
                          ),
                        ),
                      ] else if (_completed) ...[
                        ClipRRect(
                          borderRadius: BorderRadius.circular(AppRadius.sm),
                          child: const LinearProgressIndicator(
                            value: 1.0,
                            minHeight: 6,
                            valueColor: AlwaysStoppedAnimation<Color>(
                              AppColors.success,
                            ),
                          ),
                        ),
                      ] else ...[
                        FilledButton(
                          onPressed: _runInitialSync,
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(double.infinity, 48),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(AppRadius.lg),
                            ),
                          ),
                          child: const Text(
                            'Retry Sync',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                        const SizedBox(height: 10),
                        OutlinedButton(
                          onPressed: () => context.go('/vault'),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(double.infinity, 48),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(AppRadius.lg),
                            ),
                          ),
                          child: const Text(
                            'Continue to Vault',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ],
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

class _AnimatedSyncHalo extends StatelessWidget {
  final bool isDark;
  final bool syncing;
  final bool completed;
  final Color accentColor;
  final Animation<double> spinAnimation;
  final Animation<double> breathAnimation;

  const _AnimatedSyncHalo({
    required this.isDark,
    required this.syncing,
    required this.completed,
    required this.accentColor,
    required this.spinAnimation,
    required this.breathAnimation,
  });

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([spinAnimation, breathAnimation]),
      builder: (context, child) {
        final breath = breathAnimation.value;
        final scale = completed
            ? 1.04
            : syncing
            ? 0.98 + 0.04 * breath
            : 1.0;

        return Transform.scale(
          scale: scale,
          child: SizedBox(
            width: 96,
            height: 96,
            child: Stack(
              alignment: Alignment.center,
              children: [
                // Ambient breathing glow
                Container(
                  width: 88,
                  height: 88,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(
                      AppRadius.lg + (88 - 64) / 2,
                    ),
                    color: accentColor.withValues(
                      alpha: (isDark ? 0.14 : 0.09) + 0.06 * breath,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: accentColor.withValues(
                          alpha: (isDark ? 0.24 : 0.14) + 0.08 * breath,
                        ),
                        blurRadius: 24 + 8 * breath,
                        spreadRadius: 1,
                      ),
                    ],
                  ),
                ),
                // Orbiting arc while syncing
                if (syncing)
                  CustomPaint(
                    size: const Size.square(92),
                    painter: RoundedOrbitPainter(
                      color: accentColor,
                      phase: spinAnimation.value,
                      // Concentric with the 64 tile: its corner plus the gap.
                      radius: AppRadius.lg + (92 - 64) / 2,
                      trackColor: isDark
                          ? Colors.white.withValues(alpha: 0.10)
                          : Colors.black.withValues(alpha: 0.08),
                    ),
                  ),
                // Center logo or green check badge
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 240),
                  child: completed
                      ? Container(
                          key: const ValueKey('done'),
                          width: 64,
                          height: 64,
                          decoration: const BoxDecoration(
                            borderRadius: AppRadius.radiusLg,
                            color: AppColors.success,
                          ),
                          child: const Icon(
                            Icons.check_rounded,
                            color: Colors.white,
                            size: 36,
                          ),
                        )
                      : const AppLogo(key: ValueKey('logo'), size: 64),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
