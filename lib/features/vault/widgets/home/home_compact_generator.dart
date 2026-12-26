part of '../../screens/vault_home_screen.dart';

// Vault home: the compact desktop password generator.

class _DesktopCompactGenerator extends StatefulWidget {
  const _DesktopCompactGenerator();

  @override
  State<_DesktopCompactGenerator> createState() =>
      _DesktopCompactGeneratorState();
}

class _DesktopCompactGeneratorState extends State<_DesktopCompactGenerator> {
  int _length = 20;
  bool _pinMode = false;
  bool _upper = true;
  bool _lower = true;
  bool _digits = true;
  bool _symbols = true;
  bool _excludeAmbiguous = false;
  String _generated = '';
  bool _loading = false;
  bool _copied = false;

  @override
  void initState() {
    super.initState();
    _generate();
  }

  Future<void> _generate() async {
    setState(() => _loading = true);
    try {
      final pw = await VaultService.instance.generatePassword(
        rust.PasswordGeneratorOptions(
          length: _length,
          useUppercase: _pinMode ? false : _upper,
          useLowercase: _pinMode ? false : _lower,
          useDigits: _pinMode ? true : _digits,
          useSymbols: _pinMode ? false : _symbols,
          excludeAmbiguous: _pinMode ? false : _excludeAmbiguous,
        ),
      );
      if (mounted) {
        setState(() {
          _generated = pw;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _copy({bool closeAfter = false}) {
    if (_generated.isEmpty) return;
    ClipboardService.instance.copyWithAutoClear(_generated);
    setState(() => _copied = true);
    if (closeAfter) {
      Navigator.of(context).pop();
      return;
    }
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  void _setMode({required bool pin}) {
    if (_pinMode == pin) return;
    setState(() {
      _pinMode = pin;
      if (pin) {
        _length = _length.clamp(4, 12);
        if (_length > 8) _length = 6;
      } else {
        if (_length < 8) _length = 20;
      }
    });
    _generate();
  }

  void _toggleClass({
    bool? upper,
    bool? lower,
    bool? digits,
    bool? symbols,
    bool? ambiguous,
  }) {
    final nextUpper = upper ?? _upper;
    final nextLower = lower ?? _lower;
    final nextDigits = digits ?? _digits;
    final nextSymbols = symbols ?? _symbols;
    if (!nextUpper && !nextLower && !nextDigits && !nextSymbols) return;

    setState(() {
      _pinMode = false;
      _upper = nextUpper;
      _lower = nextLower;
      _digits = nextDigits;
      _symbols = nextSymbols;
      if (ambiguous != null) _excludeAmbiguous = ambiguous;
    });
    _generate();
  }

  int get _poolSize {
    if (_pinMode) return 10;
    int pool = 0;
    if (_upper) pool += _excludeAmbiguous ? 24 : 26;
    if (_lower) pool += _excludeAmbiguous ? 24 : 26;
    if (_digits) pool += _excludeAmbiguous ? 8 : 10;
    if (_symbols) pool += _excludeAmbiguous ? 31 : 32;
    return pool;
  }

  double get _entropyBits {
    final pool = _poolSize;
    if (pool <= 0 || _length <= 0) return 0.0;
    return _length * (math.log(pool) / math.ln2);
  }

  int get _strengthScore {
    final bits = _entropyBits;
    if (bits < 40) return 0;
    if (bits < 55) return 1;
    if (bits < 75) return 2;
    if (bits < 95) return 3;
    return 4;
  }

  List<TextSpan> _syntaxColoredSpans(
    String value,
    Color textColor,
    Color digitColor,
    Color symbolColor,
  ) {
    final spans = <TextSpan>[];
    for (final rune in value.runes) {
      final ch = String.fromCharCode(rune);
      final isDigit = rune >= 48 && rune <= 57;
      final isLetter =
          (rune >= 65 && rune <= 90) || (rune >= 97 && rune <= 122);
      spans.add(
        TextSpan(
          text: ch,
          style: TextStyle(
            color: isDigit ? digitColor : (isLetter ? textColor : symbolColor),
          ),
        ),
      );
    }
    return spans;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final scheme = theme.colorScheme;
    final accent = MacosUiTokens.accentOf(context);
    final symbolColor = isDark
        ? const Color(0xFFF59E0B)
        : AppPalette.amberLight;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1. Syntax-colored Password Preview Box + Regenerate circle button
        Container(
          padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
          decoration: BoxDecoration(
            color: MacosUiTokens.pillFill(isDark),
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(color: MacosUiTokens.paneBorder(isDark)),
          ),
          child: Row(
            children: [
              Expanded(
                child: _loading
                    ? const SizedBox(
                        height: 22,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: SizedBox(
                            width: 16,
                            height: 16,
                            child: RoundedSpinner(strokeWidth: 2),
                          ),
                        ),
                      )
                    : SelectableText.rich(
                        TextSpan(
                          style: TextStyle(
                            fontFamily: AppFonts.macOsMono,
                            fontFamilyFallback: AppFonts.monoFallback,
                            fontSize: 16.5,
                            height: 1.3,
                            fontWeight: FontWeight.w500,
                          ),
                          children: _syntaxColoredSpans(
                            _generated,
                            scheme.onSurface,
                            accent,
                            symbolColor,
                          ),
                        ),
                      ),
              ),
              const SizedBox(width: 10),
              Tooltip(
                message: 'Regenerate',
                child: InkWell(
                  onTap: _loading ? null : _generate,
                  customBorder: const RoundedRectangleBorder(
                    borderRadius: AppRadius.radiusSm,
                  ),
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      borderRadius: AppRadius.radiusSm,
                      color: MacosUiTokens.pillFill(isDark),
                      border: Border.all(
                        color: MacosUiTokens.paneBorder(isDark),
                      ),
                    ),
                    child: Icon(
                      CupertinoIcons.refresh,
                      size: 16,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // 2. 5-segment strength bar
        MacosStrengthSegments(score: _strengthScore, compact: true),
        const SizedBox(height: 12),

        // 3. Mode chips (Random | PIN)
        Row(
          children: [
            MacosChoiceChip(
              label: 'Random',
              selected: !_pinMode,
              onTap: () => _setMode(pin: false),
            ),
            const SizedBox(width: 6),
            MacosChoiceChip(
              label: 'PIN',
              selected: _pinMode,
              onTap: () => _setMode(pin: true),
            ),
            const Spacer(),
            Text(
              '${_entropyBits.round()} bits',
              style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
            ),
          ],
        ),
        const SizedBox(height: 10),

        // 4. Inline Length slider + bold value
        Row(
          children: [
            Text(
              'Length',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
            Expanded(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  activeTrackColor: accent,
                  thumbColor: accent,
                  trackHeight: 3.5,
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 7,
                  ),
                  overlayShape: const RoundSliderOverlayShape(
                    overlayRadius: 14,
                  ),
                ),
                child: Slider(
                  value: _length.toDouble().clamp(
                    _pinMode ? 4.0 : 8.0,
                    _pinMode ? 12.0 : 64.0,
                  ),
                  min: _pinMode ? 4 : 8,
                  max: _pinMode ? 12 : 64,
                  divisions: _pinMode ? 8 : 56,
                  onChanged: (v) {
                    setState(() => _length = v.round());
                    _generate();
                  },
                ),
              ),
            ),
            SizedBox(
              width: 24,
              child: Text(
                '$_length',
                textAlign: TextAlign.right,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
            ),
          ],
        ),

        if (!_pinMode) ...[
          const SizedBox(height: 6),
          // 5. Character set chips (A–Z | a–z | 0–9 | !@#)
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              MacosChoiceChip(
                label: 'A–Z',
                selected: _upper,
                onTap: () => _toggleClass(upper: !_upper),
              ),
              MacosChoiceChip(
                label: 'a–z',
                selected: _lower,
                onTap: () => _toggleClass(lower: !_lower),
              ),
              MacosChoiceChip(
                label: '0–9',
                selected: _digits,
                onTap: () => _toggleClass(digits: !_digits),
              ),
              MacosChoiceChip(
                label: '!@#',
                selected: _symbols,
                onTap: () => _toggleClass(symbols: !_symbols),
              ),
            ],
          ),
        ],

        const SizedBox(height: 14),

        // 6. Footer: Circular Copy + Primary pill "Copy & Close"
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Tooltip(
              message: _copied ? 'Copied' : 'Copy',
              child: InkWell(
                onTap: _copy,
                customBorder: const RoundedRectangleBorder(
                  borderRadius: AppRadius.radiusSm,
                ),
                child: Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    borderRadius: AppRadius.radiusSm,
                    color: MacosUiTokens.pillFill(isDark),
                    border: Border.all(color: MacosUiTokens.paneBorder(isDark)),
                  ),
                  child: Icon(
                    _copied
                        ? CupertinoIcons.checkmark
                        : CupertinoIcons.doc_on_doc,
                    size: 16,
                    color: _copied ? AppColors.success : scheme.onSurface,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            FilledButton(
              onPressed: () => _copy(closeAfter: true),
              style: FilledButton.styleFrom(
                backgroundColor: accent,
                foregroundColor: AppPalette.on(accent),
                shape: const RoundedRectangleBorder(
                  borderRadius: AppRadius.radiusSm,
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 10,
                ),
                minimumSize: const Size(0, 36),
              ),
              child: Text(
                _copied ? 'Copied!' : 'Copy Password',
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
