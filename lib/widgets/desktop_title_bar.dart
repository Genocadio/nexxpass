import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

const MethodChannel _kMacWindowChannel = MethodChannel(
  'com.nexxserve.nexxpass/macos_window',
);

/// Triggers macOS window dragging from a pointer/pan gesture.
Future<void> dragMacWindow() async {
  if (!kIsWeb && Platform.isMacOS) {
    try {
      await _kMacWindowChannel.invokeMethod('performWindowDrag');
    } catch (_) {}
  }
}

/// Toggles macOS window zoom/maximize.
Future<void> zoomMacWindow() async {
  if (!kIsWeb && Platform.isMacOS) {
    try {
      await _kMacWindowChannel.invokeMethod('zoom');
    } catch (_) {}
  }
}

class DesktopWindowDragRegion extends StatelessWidget {
  final Widget child;

  const DesktopWindowDragRegion({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => dragMacWindow(),
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onDoubleTap: () => zoomMacWindow(),
        onPanStart: (_) => dragMacWindow(),
        child: child,
      ),
    );
  }
}

/// In-UI matching title bar for macOS desktop.
///
/// Blends seamlessly with the app's theme and background, eliminating the
/// mismatched default native title bar. Automatically reserves 78 px on the
/// left for native macOS traffic lights (close/minimize/zoom) and provides
/// native window dragging and double-click zoom.
///
/// On mobile platforms (Android/iOS), this widget collapses to [SizedBox.shrink]
/// so mobile layout and density remain 100% untouched.
class DesktopTitleBar extends StatelessWidget implements PreferredSizeWidget {
  /// Optional title displayed in the title bar.
  final String? title;

  /// Optional custom title widget.
  final Widget? titleWidget;

  /// Optional leading widget (placed after the 78 px traffic light gap).
  final Widget? leading;

  /// Optional trailing action widgets.
  final List<Widget>? actions;

  /// Whether to render a subtle bottom divider line.
  final bool showDivider;

  /// When true, renders with a transparent background so full-bleed backdrops
  /// (such as [AmbientAuthBackdrop]) extend seamlessly behind the title bar.
  final bool transparent;

  /// Height of the title bar on macOS. Defaults to 52.0 (standard macOS unified toolbar height).
  final double height;

  const DesktopTitleBar({
    super.key,
    this.title,
    this.titleWidget,
    this.leading,
    this.actions,
    this.showDivider = false,
    this.transparent = false,
    this.height = 52.0,
  });

  @override
  Size get preferredSize =>
      (!kIsWeb && Platform.isMacOS) ? Size.fromHeight(height) : Size.zero;

  @override
  Widget build(BuildContext context) {
    if (kIsWeb || !Platform.isMacOS) {
      return const SizedBox.shrink();
    }

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final effectiveLeading =
        leading ??
        (Navigator.of(context).canPop()
            ? IconButton(
                icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 14),
                tooltip: 'Back',
                onPressed: () => Navigator.of(context).maybePop(),
              )
            : null);

    return Container(
      height: height,
      decoration: BoxDecoration(
        color: transparent
            ? Colors.transparent
            : theme.scaffoldBackgroundColor,
        border: showDivider
            ? Border(
                bottom: BorderSide(
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.08)
                      : Colors.black.withValues(alpha: 0.06),
                  width: 1.0,
                ),
              )
            : null,
      ),
      child: Stack(
        children: [
          // Window drag & double-click zoom region sits behind interactive
          // leading/action buttons so clicking Back or actions never triggers
          // native macOS performWindowDrag.
          const Positioned.fill(
            child: DesktopWindowDragRegion(child: SizedBox.expand()),
          ),
          // Safe area offset for native macOS traffic lights (80 px)
          Padding(
            padding: const EdgeInsets.only(left: 80, right: 16),
            child: Row(
              children: [?effectiveLeading, const Spacer(), ...?actions],
            ),
          ),
          // Centered title
          if (titleWidget != null || title != null)
            Positioned.fill(
              child: IgnorePointer(
                child: Center(
                  child:
                      titleWidget ??
                      Text(
                        title!,
                        style: theme.textTheme.labelMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: theme.colorScheme.onSurfaceVariant,
                          letterSpacing: 0.3,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
