import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import 'desktop_title_bar.dart';
import '../app/tokens.dart';

class DesktopSidebarSurface extends StatelessWidget {
  final double width;
  final Widget child;

  const DesktopSidebarSurface({
    super.key,
    required this.width,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 30, sigmaY: 30),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          width: width,
          decoration: BoxDecoration(
            color: isDark
                ? AppPalette.surfaceDark.withValues(alpha: 0.70)
                : AppPalette.canvasLight.withValues(alpha: 0.75),
            border: Border(
              right: BorderSide(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.08)
                    : Colors.black.withValues(alpha: 0.06),
                width: 0.8,
              ),
            ),
          ),
          child: Column(
            children: [
              const DesktopWindowDragRegion(
                child: SizedBox(height: 58, width: double.infinity),
              ),
              Expanded(child: child),
            ],
          ),
        ),
      ),
    );
  }
}
