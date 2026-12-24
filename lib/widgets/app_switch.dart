import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../app/tokens.dart';

/// NexxPass's toggle: a rounded-square track and thumb on the app's radius
/// scale, in place of Material's pill and Cupertino's capsule (a theme can
/// recolour those but not reshape them).
///
/// The track uses the control radius ([AppRadius.sm]); the thumb's corner is
/// the track's minus the gap between them, so the two stay concentric like
/// every other nested shape in the app. Colours follow the 60-30-10 scheme:
/// on is the primary (ink) track with an on-primary thumb.
class AppSwitch extends StatefulWidget {
  const AppSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.activeTrackColor,
  });

  final bool value;

  /// Null disables the switch.
  final ValueChanged<bool>? onChanged;

  /// Track colour when on; defaults to the scheme's primary.
  final Color? activeTrackColor;

  static const double trackWidth = 44;
  static const double trackHeight = 26;
  static const double gap = 3;
  static const double trackRadius = AppRadius.sm;
  static const double thumbSize = trackHeight - gap * 2;
  static const double thumbRadius = trackRadius - gap;

  @override
  State<AppSwitch> createState() => _AppSwitchState();
}

class _AppSwitchState extends State<AppSwitch> {
  bool _focused = false;

  bool get _enabled => widget.onChanged != null;

  void _toggle() {
    if (!_enabled) return;
    HapticFeedback.selectionClick();
    widget.onChanged!(!widget.value);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final on = widget.value;
    final activeTrack = widget.activeTrackColor ?? scheme.primary;
    final track = on ? activeTrack : scheme.surfaceContainerHighest;
    final thumb = on ? scheme.onPrimary : scheme.outline;
    final border = on ? activeTrack : scheme.outline;

    final body = AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOutCubic,
      width: AppSwitch.trackWidth,
      height: AppSwitch.trackHeight,
      decoration: BoxDecoration(
        color: track,
        borderRadius: BorderRadius.circular(AppSwitch.trackRadius),
        border: Border.all(color: border, width: 1.5),
      ),
      foregroundDecoration: _focused
          ? BoxDecoration(
              borderRadius: BorderRadius.circular(AppSwitch.trackRadius),
              border: Border.all(color: scheme.primary, width: 2),
            )
          : null,
      child: AnimatedAlign(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        alignment: on ? Alignment.centerRight : Alignment.centerLeft,
        child: Padding(
          // The border is drawn inside the track, so the thumb sits
          // `gap` from the track's outer edge, not from the border.
          padding: const EdgeInsets.all(AppSwitch.gap - 1.5),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            width: AppSwitch.thumbSize,
            height: AppSwitch.thumbSize,
            decoration: BoxDecoration(
              color: thumb,
              borderRadius: BorderRadius.circular(AppSwitch.thumbRadius),
            ),
          ),
        ),
      ),
    );

    return Semantics(
      toggled: on,
      enabled: _enabled,
      onTap: _enabled ? _toggle : null,
      child: FocusableActionDetector(
        enabled: _enabled,
        mouseCursor: _enabled ? SystemMouseCursors.click : MouseCursor.defer,
        onShowFocusHighlight: (v) => setState(() => _focused = v),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              _toggle();
              return null;
            },
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _toggle,
          onHorizontalDragEnd: (d) {
            final v = d.primaryVelocity ?? 0;
            if (v > 0 && !on || v < 0 && on) _toggle();
          },
          // A fixed 52 x 48 tap target around the 44 x 26 track. Fixed,
          // not minimum: a Center under loose constraints would take the
          // whole width it is offered (a ListTile's trailing slot included).
          child: SizedBox(
            width: AppSwitch.trackWidth + 8,
            height: 48,
            child: Center(
              child: Opacity(opacity: _enabled ? 1 : 0.45, child: body),
            ),
          ),
        ),
      ),
    );
  }
}

/// A list row with an [AppSwitch], replacing `SwitchListTile.adaptive`: the
/// whole row toggles, and it reads as one switch to screen readers.
class AppSwitchListTile extends StatelessWidget {
  const AppSwitchListTile({
    super.key,
    required this.value,
    required this.onChanged,
    this.title,
    this.subtitle,
    this.secondary,
    this.contentPadding,
    this.activeTrackColor,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final Widget? title;
  final Widget? subtitle;
  final Widget? secondary;
  final EdgeInsetsGeometry? contentPadding;
  final Color? activeTrackColor;

  @override
  Widget build(BuildContext context) {
    final enabled = onChanged != null;
    // Like SwitchListTile, works where no Material is above it (ListTile
    // needs one for its ink).
    return Material(
      type: MaterialType.transparency,
      child: MergeSemantics(
        child: ListTile(
          enabled: enabled,
          contentPadding: contentPadding,
          leading: secondary,
          title: title,
          subtitle: subtitle,
          trailing: ExcludeFocus(
            child: AppSwitch(
              value: value,
              onChanged: onChanged,
              activeTrackColor: activeTrackColor,
            ),
          ),
          onTap: enabled ? () => onChanged!(!value) : null,
        ),
      ),
    );
  }
}
