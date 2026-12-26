import 'package:material_ui/material_ui.dart';

import 'rounded_spinner.dart';

/// Indeterminate spinner for a [FilledButton] that is busy.
///
/// The arc is painted in [ColorScheme.primary], which is also
/// [CircularProgressIndicator]'s own default — so the point of this widget is
/// not the colour but the *invariant around it*. A busy filled button in this
/// app is always disabled (`onPressed: isLoading ? null : ...`), and Material 3
/// then paints that button's background with `onSurface` at 12% — a pale grey,
/// **not** `primary`. Two things follow:
///
///  * `primary` on that grey is the right pairing (about 4.8:1), and is what
///    Material apps show for a progress indicator in a disabled filled button.
///  * `onPrimary` — the colour a filled button's *contents* use when it is
///    enabled and indigo — is a trap here: white on that grey is about 1.3:1
///    and all but disappears, which is how a spinner ends up invisible inside
///    a button that is merely working.
///
/// So this exists to keep size and stroke in one place, and to carry the rule
/// that the busy button must be disabled. If one is ever used on an *enabled*
/// filled button, its background really is `primary` and the arc would vanish:
/// disable the button instead.
class FilledButtonSpinner extends StatelessWidget {
  const FilledButtonSpinner({super.key, this.size = 20});

  /// Edge length of the square the arc is drawn in.
  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: RoundedSpinner(
        strokeWidth: 2,
        color: Theme.of(context).colorScheme.primary,
      ),
    );
  }
}
