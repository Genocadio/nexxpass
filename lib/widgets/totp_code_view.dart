import 'package:material_ui/material_ui.dart';

import '../services/clipboard_service.dart';
import '../app/tokens.dart';
import '../services/totp_service.dart';
import 'totp_ticker.dart';

/// Seconds left in the current step of a [period]-second TOTP window at
/// [epochSeconds].
///
/// Kept a pure top-level function so the countdown math can be unit-tested
/// without a bridge, a clock, or a widget tree. Always returns `1..period`,
/// never 0, so "reached 0" can only mean the step rolled over.
int totpRemainingFor(int period, int epochSeconds) {
  final p = period <= 0 ? 30 : period;
  final ts = epochSeconds < 0 ? 0 : epochSeconds;
  return p - (ts % p);
}

/// Groups a code for readability: `123 456` (6 digits), `1234 5678` (8),
/// untouched otherwise.
String formatTotpCode(String code) {
  switch (code.length) {
    case 6:
      return '${code.substring(0, 3)} ${code.substring(3)}';
    case 8:
      return '${code.substring(0, 4)} ${code.substring(4)}';
    default:
      return code;
  }
}

/// A live authenticator code with its countdown.
///
/// The code is fetched from [TotpService] (the Rust core in production) once
/// on mount and once per step rollover; between refreshes the countdown ticks
/// off the wall clock, so the bridge is hit once per period (30 s by
/// default), not once per second.
/// Tapping the view copies the current code through [ClipboardService] and
/// reports it to [onCopied] so a screen can show its own confirmation.
class TotpCodeView extends StatefulWidget {
  const TotpCodeView({
    super.key,
    required this.stored,
    this.onCopied,
    this.large = false,
    this.now,
  });

  /// Bare base32 key or `otpauth://` URI. Empty renders nothing at all;
  /// an unparseable value renders a muted error instead of a code.
  final String stored;

  /// Called with the code after a successful copy, for a confirmation banner.
  final ValueChanged<String>? onCopied;

  /// Detail-screen presentation for an authenticator-only record: a bigger
  /// code that reads as the subject of the screen rather than a footnote.
  final bool large;

  /// Clock seam for tests: pin and advance time instead of waiting on the
  /// wall clock. Null (production) reads `DateTime.now()` on every tick.
  final DateTime Function()? now;

  @override
  State<TotpCodeView> createState() => _TotpCodeViewState();
}

class _TotpCodeViewState extends State<TotpCodeView> {
  /// Whether this view is subscribed to the shared [TotpTicker] — one timer
  /// for the whole app, not one per code on screen.
  bool _listening = false;
  String? _code;
  String? _error;
  int _period = 30;
  int _remaining = 0;

  @override
  void initState() {
    super.initState();
    _startTickerIfLive();
    if (widget.stored.isNotEmpty) _fetch();
  }

  /// The countdown only ticks while there is (or becomes) something to
  /// count down: an empty field subscribes to nothing at all.
  void _startTickerIfLive() {
    if (widget.stored.isNotEmpty && !_listening) {
      _listening = true;
      TotpTicker.instance.addListener(_onTick);
    }
  }

  void _stopTicking() {
    if (!_listening) return;
    _listening = false;
    TotpTicker.instance.removeListener(_onTick);
  }

  @override
  void didUpdateWidget(TotpCodeView old) {
    super.didUpdateWidget(old);
    if (old.stored != widget.stored) {
      if (widget.stored.isEmpty) {
        _stopTicking();
        setState(() {
          _code = null;
          _error = null;
          _remaining = 0;
        });
      } else {
        _startTickerIfLive();
        _fetch();
      }
    }
  }

  @override
  void dispose() {
    _stopTicking();
    super.dispose();
  }

  int get _nowSeconds {
    final at = widget.now?.call() ?? DateTime.now();
    return at.millisecondsSinceEpoch ~/ 1000;
  }

  Future<void> _fetch() async {
    final res = await TotpService.instance.generate(widget.stored, _nowSeconds);
    if (!mounted) return;
    setState(() {
      if (res.valid) {
        _code = res.code;
        _error = null;
        _period = res.period <= 0 ? 30 : res.period;
        _remaining = res.remaining;
      } else {
        _code = null;
        _error = res.error;
        _period = 30;
        _remaining = 0;
      }
    });
  }

  void _onTick() {
    if (!mounted) return;
    // The shared ticker is finer-grained than the countdown: only re-render
    // when the second actually changed (or the step rolled over).
    _tick();
  }

  void _tick() {
    // Nothing to refresh while a fetch is in flight or the setup is invalid
    // (parse failures are deterministic, so retrying every tick is wasted).
    if (_code == null || _period <= 0) return;
    final remaining = totpRemainingFor(_period, _nowSeconds);
    if (remaining > _remaining) {
      // The step rolled over (or the clock moved): the code is stale.
      _fetch();
    } else if (remaining != _remaining && mounted) {
      setState(() => _remaining = remaining);
    }
  }

  void _copy() {
    final code = _code;
    if (code == null) return;
    ClipboardService.instance.copyWithAutoClear(code);
    widget.onCopied?.call(code);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.stored.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;

    if (_error != null) {
      return Text(
        'Authenticator setup is invalid: $_error',
        style: Theme.of(context).textTheme.bodySmall
            ?.copyWith(color: scheme.error),
      );
    }
    final code = _code;
    if (code == null) {
      return const SizedBox.shrink();
    }

    final progress = _remaining / _period;
    return InkWell(
      borderRadius: AppRadius.radiusSm,
      onTap: _copy,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    formatTotpCode(code),
                    style: TextStyle(
                      fontFamily: AppFonts.macOsMono,
                      fontFamilyFallback: AppFonts.monoFallback,
                      fontSize: widget.large ? 34 : 24,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 1.5,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: LinearProgressIndicator(
                      value: progress,
                      minHeight: 4,
                      backgroundColor: scheme.surfaceContainerHighest,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            SizedBox(
              width: 40,
              child: Text(
                '${_remaining}s',
                textAlign: TextAlign.end,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: _remaining <= 5
                      ? scheme.error
                      : scheme.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(width: 4),
            IconButton(
              icon: const Icon(Icons.copy_outlined, size: 20),
              tooltip: 'Copy code',
              onPressed: _copy,
            ),
          ],
        ),
      ),
    );
  }
}
