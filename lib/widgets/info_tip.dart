import 'package:material_ui/material_ui.dart';

/// An ⓘ that explains a setting on hover, and to screen readers.
class InfoTip extends StatelessWidget {
  const InfoTip(this.message, {super.key});
  final String message;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: message,
      waitDuration: const Duration(milliseconds: 300),
      child: Icon(
        Icons.info_outline_rounded,
        size: 16,
        semanticLabel: message,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
  }
}
