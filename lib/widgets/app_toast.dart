import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app/tokens.dart';
import '../core/utils/platform_ui.dart';

/// What a toast reports: shapes its icon.
enum ToastTone { info, success, error }

/// Small, short-lived confirmations: "Copied", "Saved", "Could not sync".
///
/// A toast is a compact capsule that sizes to its text, floats above the
/// content and goes away on its own; it never takes the full width the way a
/// snack bar does, and it carries no buttons. Anything the person must act on
/// is a notice or a dialog, not a toast.
///
/// One toast shows at a time: a new one replaces the last, so quick repeated
/// copies don't queue up a backlog.
abstract final class AppToast {
  static OverlayEntry? _entry;
  static _ToastViewState? _shown;

  /// Shows [message].
  static void show(
    BuildContext context,
    String message, {
    ToastTone tone = ToastTone.info,
    IconData? icon,
    Duration? duration,
  }) {
    _present(
      context,
      Text(message),
      tone: tone,
      icon: icon,
      duration: duration ?? _durationFor(message, tone),
    );
  }

  static void success(BuildContext context, String message) =>
      show(context, message, tone: ToastTone.success);

  static void error(BuildContext context, String message) =>
      show(context, message, tone: ToastTone.error);

  /// Shows a [SnackBar]'s content as a toast, so existing call sites keep
  /// their wording. The tone comes from the bar's colour, or from the words
  /// when the bar is a plain message.
  static void snack(BuildContext context, SnackBar bar) {
    if (!context.mounted) return;
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay != null) snackOn(overlay, bar);
  }

  /// [snack] on an overlay captured earlier: for a message shown after the
  /// widget that asked for it has gone (a dialog that closes first).
  static void snackOn(OverlayState overlay, SnackBar bar) {
    if (!overlay.mounted) return;
    final content = bar.content;
    final text = content is Text ? (content.data ?? '') : '';
    var tone = _toneOf(text);
    final bg = bar.backgroundColor;
    if (bg != null && bg == Theme.of(overlay.context).colorScheme.error) {
      tone = ToastTone.error;
    }
    // A bar that already lays out its own icon keeps it.
    final hasOwnIcon = content is! Text;
    _presentOn(
      overlay,
      content,
      tone: hasOwnIcon ? ToastTone.info : tone,
      icon: null,
      duration: _clamp(bar.duration, text, tone),
    );
  }

  /// Removes the toast now (tests, or a screen that is going away).
  static void hide() {
    _entry?.remove();
    _entry = null;
  }

  static void _present(
    BuildContext context,
    Widget content, {
    required ToastTone tone,
    required IconData? icon,
    required Duration duration,
  }) {
    if (!context.mounted) return;
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    _presentOn(overlay, content, tone: tone, icon: icon, duration: duration);
  }

  static void _presentOn(
    OverlayState overlay,
    Widget content, {
    required ToastTone tone,
    required IconData? icon,
    required Duration duration,
  }) {
    final shown = _shown;
    if (_entry != null && shown != null && shown.mounted) {
      shown.replace(content, tone, icon, duration);
      return;
    }
    hide();
    final entry = OverlayEntry(
      builder: (_) => _ToastView(
        content: content,
        tone: tone,
        icon: icon,
        duration: duration,
        onDone: () {
          if (_entry != null) hide();
        },
      ),
    );
    _entry = entry;
    overlay.insert(entry);
  }

  static final RegExp _errorWords = RegExp(
    r"^(error|could ?n[o']t|cannot|can't|failed|unable|invalid|wrong|incorrect)|\b(failed|error)\b",
    caseSensitive: false,
  );
  static final RegExp _successWords = RegExp(
    r'\b(copied|saved|enabled|updated|removed|deleted|added|exported|imported|restored|created|connected|synced|renamed|moved|done|approved|revoked|cleared|turned off|turned on)\b',
    caseSensitive: false,
  );

  static ToastTone _toneOf(String text) {
    if (text.isEmpty) return ToastTone.info;
    if (_errorWords.hasMatch(text)) return ToastTone.error;
    if (_successWords.hasMatch(text)) return ToastTone.success;
    return ToastTone.info;
  }

  /// Long enough to read: about 1.6s for "Copied", more for longer text and
  /// errors, never more than 5s.
  static Duration _durationFor(String text, ToastTone tone) {
    final ms = 1400 + text.length * 35 + (tone == ToastTone.error ? 1200 : 0);
    return Duration(milliseconds: ms.clamp(1600, 5000));
  }

  static Duration _clamp(Duration asked, String text, ToastTone tone) {
    final natural = _durationFor(text, tone);
    // SnackBar's default (4s) was never a choice the call site made.
    if (asked == const Duration(milliseconds: 4000)) return natural;
    final ms = asked.inMilliseconds.clamp(1400, 5000);
    return Duration(milliseconds: ms);
  }
}

class _ToastView extends StatefulWidget {
  const _ToastView({
    required this.content,
    required this.tone,
    required this.icon,
    required this.duration,
    required this.onDone,
  });

  final Widget content;
  final ToastTone tone;
  final IconData? icon;
  final Duration duration;
  final VoidCallback onDone;

  @override
  State<_ToastView> createState() => _ToastViewState();
}

class _ToastViewState extends State<_ToastView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 160),
    reverseDuration: const Duration(milliseconds: 140),
  )..forward();
  Timer? _timer;
  late Widget _content = widget.content;
  late ToastTone _tone = widget.tone;
  late IconData? _icon = widget.icon;

  @override
  void initState() {
    super.initState();
    AppToast._shown = this;
    _schedule(widget.duration);
  }

  void replace(Widget content, ToastTone tone, IconData? icon, Duration d) {
    setState(() {
      _content = content;
      _tone = tone;
      _icon = icon;
    });
    _anim.forward();
    _schedule(d);
  }

  void _schedule(Duration d) {
    _timer?.cancel();
    _timer = Timer(d, () async {
      if (!mounted) return;
      await _anim.reverse();
      if (mounted) widget.onDone();
    });
  }

  @override
  void dispose() {
    if (AppToast._shown == this) AppToast._shown = null;
    _timer?.cancel();
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    // Phones: above the floating dock. Desktop: near the window's bottom.
    final bottom = isDesktopUi ? 24.0 : media.viewPadding.bottom + 96;
    final icon =
        _icon ??
        switch (_tone) {
          ToastTone.success => Icons.check_circle_rounded,
          ToastTone.error => Icons.error_rounded,
          ToastTone.info => null,
        };
    final iconColor = switch (_tone) {
      ToastTone.success => AppPalette.greenDark,
      ToastTone.error => AppPalette.redDark,
      ToastTone.info => AppPalette.surfaceLight,
    };
    final curved = CurvedAnimation(parent: _anim, curve: Curves.easeOutCubic);

    return Positioned(
      left: 16,
      right: 16,
      bottom: bottom + media.viewInsets.bottom,
      child: IgnorePointer(
        child: Center(
          child: FadeTransition(
            opacity: curved,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, 0.25),
                end: Offset.zero,
              ).animate(curved),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 340),
                child: Material(
                  type: MaterialType.transparency,
                  child: Semantics(
                    liveRegion: true,
                    container: true,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: AppPalette.inkLight.withValues(alpha: 0.94),
                        borderRadius: AppRadius.radiusMd,
                        border: isDark
                            ? Border.all(
                                color: Colors.white.withValues(alpha: 0.12),
                              )
                            : null,
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.18),
                            blurRadius: 12,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (icon != null) ...[
                              Icon(icon, size: 16, color: iconColor),
                              const SizedBox(width: 8),
                            ],
                            Flexible(
                              child: DefaultTextStyle(
                                style: const TextStyle(
                                  color: AppPalette.surfaceLight,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                  height: 1.3,
                                ),
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                child: IconTheme.merge(
                                  data: const IconThemeData(size: 16),
                                  child: _content,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
