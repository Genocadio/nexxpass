import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../app/tokens.dart';
import '../core/utils/platform_ui.dart';

/// Adaptive container that centers and constrains authentication and onboarding
/// surfaces on macOS and wider desktop screens, preventing overly wide layouts.
///
/// On desktop windows or tablet viewports, it renders a refined, macOS-style
/// frosted card with rounded corners, subtle border, and soft elevation. On
/// mobile screens, it renders full-width content with standard mobile padding.
class DesktopAuthCard extends StatelessWidget {
  /// The form or content to display inside the card.
  final Widget child;

  /// Maximum card width on desktop viewports. Defaults to 460.
  final double maxWidth;

  /// Optional custom padding inside the card.
  final EdgeInsetsGeometry? padding;

  /// Optional custom header (e.g., App bar or back button).
  final Widget? header;

  const DesktopAuthCard({
    super.key,
    required this.child,
    this.maxWidth = 460,
    this.padding,
    this.header,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return LayoutBuilder(
      builder: (context, constraints) {
        final screenWidth = constraints.maxWidth;

        // Desktop layout triggers when there is enough horizontal room
        // for the card plus margin (or specifically on desktop platforms when room permits).
        final isDesktopPlatform = isDesktopUi;
        final useDesktopCard =
            screenWidth > (maxWidth + 48) ||
            (isDesktopPlatform && screenWidth > 540);

        if (!useDesktopCard) {
          // Standard full-width mobile layout
          return child;
        }

        final compactHeight = constraints.maxHeight < 680;
        final cardPadding =
            padding ??
            EdgeInsets.symmetric(
              horizontal: 32,
              vertical: compactHeight ? 22 : 36,
            );

        return Center(
          child: SingleChildScrollView(
            padding: EdgeInsets.symmetric(
              horizontal: 24,
              vertical: compactHeight ? 12 : 28,
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (header != null) ...[
                    header!,
                    SizedBox(height: compactHeight ? 10 : 16),
                  ],
                  Container(
                    decoration: BoxDecoration(
                      color: isDark
                          ? AppPalette.surfaceDark.withValues(alpha: 0.95)
                          : Colors.white.withValues(alpha: 0.98),
                      borderRadius: BorderRadius.circular(AppRadius.lg),
                      border: Border.all(
                        color: isDark
                            ? Colors.white.withValues(alpha: 0.12)
                            : Colors.black.withValues(alpha: 0.08),
                        width: 1.2,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(
                            alpha: isDark ? 0.35 : 0.06,
                          ),
                          blurRadius: 32,
                          offset: const Offset(0, 10),
                        ),
                      ],
                    ),
                    padding: cardPadding,
                    child: child,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
