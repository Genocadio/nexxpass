part of '../../screens/record_edit_screen.dart';

// Record editor: the inline password generator.

/// Inline password generator widget used inside RecordEditScreen.
class _InlinePasswordGenerator extends StatefulWidget {
  final void Function(String) onUse;
  const _InlinePasswordGenerator({required this.onUse});

  @override
  State<_InlinePasswordGenerator> createState() =>
      _InlinePasswordGeneratorState();
}

class _InlinePasswordGeneratorState extends State<_InlinePasswordGenerator> {
  int _length = 20;
  bool _upper = true, _lower = true, _digits = true, _symbols = true;
  String _generated = '';
  String? _error;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _generate();
  }

  Future<void> _generate() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final pw = await VaultService.instance.generatePassword(
        rust.PasswordGeneratorOptions(
          length: _length,
          useUppercase: _upper,
          useLowercase: _lower,
          useDigits: _digits,
          useSymbols: _symbols,
          excludeAmbiguous: false,
        ),
      );
      if (mounted) {
        setState(() {
          _generated = pw;
          _error = null;
          _loading = false;
        });
      }
    } catch (e) {
      // Never put an error message where the password goes: "Use this
      // password" must not be able to insert it into a record.
      final msg = e.toString().contains('character class')
          ? 'Enable at least one character class.'
          : 'Could not generate a password. Try again.';
      if (mounted) {
        setState(() {
          _generated = '';
          _error = msg;
          _loading = false;
        });
      }
    }
  }

  /// Applies a character-class chip tap. A password needs at least one
  /// class, so the last selected chip refuses to switch off instead of
  /// leaving the generator with nothing to draw from.
  void _setClass({bool? upper, bool? lower, bool? digits, bool? symbols}) {
    final nextUpper = upper ?? _upper;
    final nextLower = lower ?? _lower;
    final nextDigits = digits ?? _digits;
    final nextSymbols = symbols ?? _symbols;
    if (!nextUpper && !nextLower && !nextDigits && !nextSymbols) return;
    setState(() {
      _upper = nextUpper;
      _lower = nextLower;
      _digits = nextDigits;
      _symbols = nextSymbols;
    });
    _generate();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final skipBlur = !kIsWeb && Platform.isAndroid;
    final primaryBlack = theme.colorScheme.primary;
    final onPrimaryBlack = theme.colorScheme.onPrimary;

    final panel = Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark
            ? AppPalette.surfaceDark.withValues(alpha: skipBlur ? 0.95 : 0.8)
            : AppPalette.canvasLight.withValues(alpha: skipBlur ? 0.96 : 0.9),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.1)
              : Colors.black.withValues(alpha: 0.08),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: _error != null
                    ? Text(
                        _error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                          fontSize: 13,
                        ),
                      )
                    : Text(
                        _loading ? '…generating…' : _generated,
                        style: TextStyle(
                          fontFamily: AppFonts.macOsMono,
                          fontFamilyFallback: AppFonts.monoFallback,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 1.1,
                        ),
                      ),
              ),
              IconButton(
                icon: const Icon(Icons.refresh_rounded),
                tooltip: 'Regenerate',
                onPressed: _generate,
              ),
            ],
          ),
          Slider(
            value: _length.toDouble(),
            min: 8,
            // Same range the standalone generator and the Rust core offer
            // (8–128): this used to silently cap the inline one at 64.
            max: 128,
            divisions: 120,
            activeColor: primaryBlack,
            inactiveColor: isDark
                ? Colors.white.withValues(alpha: 0.2)
                : Colors.black.withValues(alpha: 0.15),
            label: '$_length',
            onChanged: (v) => setState(() => _length = v.round()),
            onChangeEnd: (_) => _generate(),
          ),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              FilterChip(
                label: const Text('A-Z'),
                selected: _upper,
                onSelected: (v) => _setClass(upper: v),
              ),
              FilterChip(
                label: const Text('a-z'),
                selected: _lower,
                onSelected: (v) => _setClass(lower: v),
              ),
              FilterChip(
                label: const Text('0-9'),
                selected: _digits,
                onSelected: (v) => _setClass(digits: v),
              ),
              FilterChip(
                label: const Text('#@!'),
                selected: _symbols,
                onSelected: (v) => _setClass(symbols: v),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: primaryBlack,
                foregroundColor: onPrimaryBlack,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                padding: const EdgeInsets.symmetric(vertical: 12),
              ),
              onPressed: _generated.isNotEmpty && !_loading && _error == null
                  ? () => widget.onUse(_generated)
                  : null,
              child: const Text(
                'Use this password',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ],
      ),
    );

    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: skipBlur
          ? panel
          : BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
              child: panel,
            ),
    );
  }
}
