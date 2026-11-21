import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/tokens.dart';
import '../features/vault/providers/vault_provider.dart';
import '../services/clipboard_service.dart';
import '../services/totp_service.dart';
import 'totp_code_view.dart' show formatTotpCode, totpRemainingFor;
import 'totp_ticker.dart';

/// The current 2FA code for one list row, with the ring that counts it down.
///
/// This is the list-row half of the authenticator display: the detail screen
/// gets [TotpCodeView], a large code with a bar and a copy button, which needs
/// a screen of its own. A list row needs the same information in a fraction of
/// the height — the code, its remaining life, and a tap that copies — so the
/// row itself can answer "what's the code?" without the user opening anything.
///
/// The secret is not in the list projection (see [totpSecretsProvider]); the
/// row fetches it once on first mount and drops it when the list unmounts.
/// Between refreshes the countdown ticks off [TotpTicker] — the app's single
/// shared timer — so a screenful of these costs one timer, and the bridge is
/// hit once per period rather than once per second.
class TotpListCode extends ConsumerStatefulWidget {
  const TotpListCode({
    super.key,
    required this.uuid,
    this.onCopied,
    this.now,
    this.height = 26,
  });

  /// Record whose authenticator code is shown.
  final String uuid;

  /// Called with the code after a successful copy, so a host can assert on it
  /// or show its own confirmation.
  final ValueChanged<String>? onCopied;

  /// Clock seam for tests: pin and advance time instead of waiting on the
  /// wall clock. Null (production) reads `DateTime.now()` on every tick.
  final DateTime Function()? now;

  /// Height reserved for the row, including while the secret is still loading
  /// — a code that appears late must not shove the list around.
  final double height;

  @override
  ConsumerState<TotpListCode> createState() => _TotpListCodeState();
}

class _TotpListCodeState extends ConsumerState<TotpListCode> {
  /// Whether the secret fetch has been kicked off: the provider tells us the
  /// secret is missing, which is also true while that very fetch is in flight.
  bool _requested = false;

  /// Whether the code itself is being generated, so a rebuild during the
  /// await does not start a second call.
  bool _generating = false;

  /// Whether generation threw. A row that cannot produce a code shows its
  /// reserved space and nothing else — but it must not keep re-hitting a
  /// bridge that is already unhappy on every rebuild.
  bool _failed = false;

  bool _listening = false;
  bool _copied = false;
  Timer? _confirmTimer;

  String? _code;
  int _period = 30;
  int _remaining = 0;

  @override
  void initState() {
    super.initState();
    _requestSecret();
    _startTicking();
  }

  @override
  void dispose() {
    _stopTicking();
    _confirmTimer?.cancel();
    _code = null;
    super.dispose();
  }

  /// The countdown only ticks once there is something to count down.
  void _startTicking() {
    if (_listening) return;
    _listening = true;
    TotpTicker.instance.addListener(_onTick);
  }

  void _stopTicking() {
    if (!_listening) return;
    _listening = false;
    TotpTicker.instance.removeListener(_onTick);
  }

  void _requestSecret() {
    if (_requested) return;
    _requested = true;
    unawaited(ensureTotpSecret(ref.read, widget.uuid));
  }

  int get _nowSeconds {
    final at = widget.now?.call() ?? DateTime.now();
    return at.millisecondsSinceEpoch ~/ 1000;
  }

  /// Fraction of the current step still to run.
  ///
  /// Deliberately continuous rather than `_remaining / _period`: whole seconds
  /// would make the ring jump a thirtieth at a time and repaint only on the
  /// second boundary, where it reads as stuck. Off the same clock as the
  /// countdown, so the two never disagree.
  double get _progress {
    if (_period <= 0) return 1.0;
    final at = widget.now?.call() ?? DateTime.now();
    final stepMs = _period * 1000;
    return ((stepMs - at.millisecondsSinceEpoch % stepMs) / stepMs)
        .clamp(0.0, 1.0);
  }

  Future<void> _generate(String stored) async {
    if (_generating) return;
    _generating = true;
    try {
      final res = await TotpService.instance.generate(stored, _nowSeconds);
      if (!mounted) return;
      setState(() {
        if (res.valid) {
          _code = res.code;
          _period = res.period <= 0 ? 30 : res.period;
          _remaining = res.remaining;
        } else {
          // Parse failures are deterministic, so there is nothing worth
          // retrying: the row simply shows no code.
          _code = null;
          _period = 30;
          _remaining = 0;
        }
      });
    } catch (_) {
      // A bridge failure must not take the list with it. The row keeps the
      // height it reserved and stays silent; the next mount (scrolling the
      // row back into view) tries again, which is the retry that costs
      // nothing rather than one per rebuild.
      if (mounted) setState(() => _failed = true);
    } finally {
      _generating = false;
    }
  }

  void _onTick() {
    if (!mounted) return;
    if (_code == null || _period <= 0) return;
    final remaining = totpRemainingFor(_period, _nowSeconds);
    if (remaining > _remaining) {
      // The step rolled over: the code on screen just went stale.
      final secret = ref.read(totpSecretsProvider)[widget.uuid];
      if (secret != null && secret.isNotEmpty) {
        unawaited(_generate(secret));
        return;
      }
    }
    // A rebuild per tick is what makes the ring sweep rather than snap. The
    // ticker is shared, so a screenful of these costs one frame either way.
    setState(() => _remaining = remaining);
  }

  void _copy() {
    final code = _code;
    if (code == null) return;
    ClipboardService.instance.copyWithAutoClear(code);
    widget.onCopied?.call(code);
    setState(() => _copied = true);
    _confirmTimer?.cancel();
    _confirmTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _copied = false);
    });
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('2FA code copied.'),
          duration: Duration(seconds: 2),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final secret = ref.watch(totpSecretsProvider)[widget.uuid];

    // No secret yet: hold the space so the row's height never changes under
    // the user, and ask for it on the first build that needs one.
    if (secret == null || secret.isEmpty) {
      _requestSecret();
      return SizedBox(height: widget.height);
    }
    if (_code == null && !_generating && !_failed) unawaited(_generate(secret));

    final code = _code;
    final progress = _progress;
    // A code about to expire is worth more of the user's attention than the
    // same ring in the brand colour.
    final urgent = _remaining > 0 && _remaining <= (_period * 0.2);

    return SizedBox(
      height: widget.height,
      // Same affordance the ring-button it replaced carried: a long-press
      // names the action. Long-press only, so the tooltip's recognizer never
      // competes with the tap that copies.
      child: Tooltip(
        message: 'Copy 2FA code',
        child: Semantics(
          button: true,
          label: code == null
              ? 'Loading 2FA code'
              : 'Copy 2FA code ${formatTotpCode(code)}',
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: AppRadius.radiusSm,
              onTap: code == null ? null : _copy,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  RepaintBoundary(
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          CircularProgressIndicator(
                            value: progress,
                            strokeWidth: 2,
                            backgroundColor: scheme.surfaceContainerHighest,
                            valueColor: AlwaysStoppedAnimation<Color>(
                              _copied
                                  ? AppColors.success
                                  : (urgent ? scheme.error : scheme.primary),
                            ),
                          ),
                          // A bare arc at 20px reads as a spinner; the clock
                          // glyph is what says "countdown", and it gives way to
                          // the check while a copy is confirmed.
                          if (_copied)
                            const Icon(Icons.check, size: 12, color: AppColors.success)
                          else
                            Icon(
                              Icons.schedule,
                              size: 10,
                              color: urgent ? scheme.error : scheme.primary,
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    code == null ? '' : formatTotpCode(code),
                    style: TextStyle(
                      fontFamily: AppFonts.macOsMono,
                      fontFamilyFallback: AppFonts.monoFallback,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.5,
                      color: urgent ? scheme.error : scheme.onSurface,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
