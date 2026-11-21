import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/rust/api/core.dart' as rust;
import '../../../services/vault_service.dart';
import '../../../services/clipboard_service.dart';
import '../../../app/tokens.dart';
import '../../../widgets/floating_pill_header.dart';

class PasswordGeneratorScreen extends StatefulWidget {
  final bool showAppBar;
  final EdgeInsets? padding;

  const PasswordGeneratorScreen({
    super.key,
    this.showAppBar = true,
    this.padding,
  });

  @override
  State<PasswordGeneratorScreen> createState() =>
      _PasswordGeneratorScreenState();
}

class _PasswordGeneratorScreenState extends State<PasswordGeneratorScreen> {
  int _length = 20;
  bool _upper = true, _lower = true, _digits = true, _symbols = true;
  bool _excludeAmbiguous = false;
  String _generated = '';
  String? _error;
  bool _loading = false;
  String? _copyConfirmation;

  static const List<int> _quickPresets = [12, 16, 20, 24, 32];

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
          excludeAmbiguous: _excludeAmbiguous,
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
      if (mounted) {
        final msg = e.toString().contains('character class')
            ? 'Enable at least one character class.'
            : 'Could not generate a password. Try again.';
        setState(() {
          _generated = '';
          _error = msg;
          _loading = false;
        });
      }
    }
  }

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

  void _copyPassword() {
    if (_generated.isEmpty || _error != null) return;
    final timeout = ClipboardService.instance.copyWithAutoClear(_generated);
    setState(
      () => _copyConfirmation =
          'Copied. Clipboard clears in ${timeout.inSeconds}s.',
    );
    Future.delayed(const Duration(seconds: 4), () {
      if (mounted) setState(() => _copyConfirmation = null);
    });
  }

  int get _poolSize {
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

  (String label, Color color, int score, String detail) get _strengthMeta {
    final bits = _entropyBits;
    if (bits < 45) {
      return (
        'Weak',
        AppColors.strength[0],
        1,
        'Short or limited character set. Vulnerable to fast guessing.',
      );
    }
    if (bits < 60) {
      return (
        'Fair',
        AppColors.strength[1],
        2,
        'Acceptable for non-sensitive accounts, but easy to crack.',
      );
    }
    if (bits < 75) {
      return (
        'Good',
        AppColors.strength[2],
        3,
        'Solid entropy. Adequate for standard personal logins.',
      );
    }
    if (bits < 90) {
      return (
        'Strong',
        AppColors.strength[3],
        4,
        'High entropy. Resistant against modern GPU brute-force attacks.',
      );
    }
    return (
      'Very Strong',
      AppColors.strength[4],
      5,
      'Maximum entropy. Cryptographically robust against offline cracking.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final strength = _strengthMeta;

    final skipBlur = !kIsWeb && Platform.isAndroid;

    final heroCard = Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: isDark
            ? const Color(0xFF14141E).withValues(alpha: skipBlur ? 0.92 : 0.58)
            : Colors.white.withValues(alpha: skipBlur ? 0.95 : 0.55),
        borderRadius: BorderRadius.circular(28),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.20)
              : Colors.white.withValues(alpha: 0.90),
          width: 1.4,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.45 : 0.12),
            blurRadius: skipBlur ? 8 : 32,
            offset: Offset(0, skipBlur ? 2 : 10),
          ),
        ],
      ),
      child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        // Password Text Box
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 20,
                          ),
                          decoration: BoxDecoration(
                            color: isDark
                                ? Colors.black.withValues(alpha: 0.32)
                                : Colors.black.withValues(alpha: 0.04),
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(
                              color: isDark
                                  ? Colors.white.withValues(alpha: 0.10)
                                  : Colors.black.withValues(alpha: 0.06),
                              width: 1.2,
                            ),
                          ),
                          child: _loading
                              ? const Center(
                                  child: SizedBox(
                                    width: 26,
                                    height: 26,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2.5,
                                    ),
                                  ),
                                )
                              : _error != null
                              ? Text(
                                  _error!,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: theme.colorScheme.error,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w500,
                                  ),
                                )
                              : SelectableText(
                                  _generated,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontFamily: AppFonts.macOsMono,
                                    fontFamilyFallback: AppFonts.monoFallback,
                                    fontSize: _length > 32
                                        ? 15
                                        : (_length > 20 ? 17 : 20),
                                    letterSpacing: 1.4,
                                    fontWeight: FontWeight.w600,
                                    color: isDark
                                        ? Colors.white
                                        : AppColors.mainBlack,
                                  ),
                                ),
                        ),

                        const SizedBox(height: 16),

                        // Strength Progress Bar (5 Equal Segments)
                        Row(
                          children: List.generate(5, (index) {
                            final filled = index < strength.$3;
                            return Expanded(
                              child: Container(
                                height: 5,
                                margin: EdgeInsets.only(
                                  right: index < 4 ? 4 : 0,
                                ),
                                decoration: BoxDecoration(
                                  color: filled
                                      ? strength.$2
                                      : (isDark
                                          ? Colors.white.withValues(alpha: 0.12)
                                          : Colors.black.withValues(alpha: 0.08)),
                                  borderRadius: BorderRadius.circular(3),
                                ),
                              ),
                            );
                          }),
                        ),

                        const SizedBox(height: 10),

                        // Strength & Entropy Readout Row
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.shield_rounded,
                                  size: 16,
                                  color: strength.$2,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  strength.$1,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: strength.$2,
                                    letterSpacing: 0.3,
                                  ),
                                ),
                              ],
                            ),
                            Text(
                              '${_entropyBits.round()} bits • $_poolSize pool',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: isDark
                                    ? Colors.white.withValues(alpha: 0.65)
                                    : Colors.black.withValues(alpha: 0.55),
                              ),
                            ),
                          ],
                        ),

                        const SizedBox(height: 4),

                        // Understandable Strength Hint
                        Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            strength.$4,
                            style: TextStyle(
                              fontSize: 11.5,
                              height: 1.3,
                              color: isDark
                                  ? Colors.white.withValues(alpha: 0.50)
                                  : Colors.black.withValues(alpha: 0.50),
                            ),
                          ),
                        ),

                        const SizedBox(height: 18),

                        // Centered Action Buttons
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            // Copy Pill Button (Obsidian Black)
                            Expanded(
                              child: FilledButton.icon(
                                onPressed: _loading ||
                                        _error != null ||
                                        _generated.isEmpty
                                    ? null
                                    : _copyPassword,
                                icon: Icon(
                                  _copyConfirmation != null
                                      ? Icons.check_rounded
                                      : Icons.copy_rounded,
                                  size: 18,
                                ),
                                label: Text(
                                  _copyConfirmation != null ? 'Copied' : 'Copy',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 14,
                                  ),
                                ),
                                style: FilledButton.styleFrom(
                                  backgroundColor: isDark
                                      ? Colors.white
                                      : AppColors.mainBlack,
                                  foregroundColor: isDark
                                      ? AppColors.mainBlack
                                      : Colors.white,
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 13,
                                  ),
                                  shape: const StadiumBorder(),
                                  elevation: 0,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            // Regenerate Pill Button (Frosted Outline)
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: _loading ? null : _generate,
                                icon: const Icon(
                                  Icons.refresh_rounded,
                                  size: 18,
                                ),
                                label: const Text(
                                  'Regenerate',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 14,
                                  ),
                                ),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: isDark
                                      ? Colors.white
                                      : AppColors.mainBlack,
                                  side: BorderSide(
                                    color: isDark
                                        ? Colors.white.withValues(alpha: 0.25)
                                        : Colors.black.withValues(alpha: 0.18),
                                    width: 1.3,
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 13,
                                  ),
                                  shape: const StadiumBorder(),
                                ),
                              ),
                            ),
                          ],
                        ),

                        // Copy Auto-clear Notification Pill
                        if (_copyConfirmation != null) ...[
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.success.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                color: AppColors.success.withValues(alpha: 0.35),
                                width: 1,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.check_circle_rounded,
                                  size: 14,
                                  color: AppColors.success,
                                ),
                                const SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    _copyConfirmation!,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w500,
                                      color: AppColors.success,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
    );

    final lengthCard = Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      decoration: BoxDecoration(
        color: isDark
            ? const Color(0xFF14141E).withValues(alpha: skipBlur ? 0.90 : 0.50)
            : Colors.white.withValues(alpha: skipBlur ? 0.94 : 0.50),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.16)
              : Colors.white.withValues(alpha: 0.85),
          width: 1.2,
        ),
      ),
      child: Column(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        // Centered Header & Length Badge
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'Length',
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.2,
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: isDark
                                    ? Colors.white.withValues(alpha: 0.15)
                                    : AppColors.mainBlack.withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: isDark
                                      ? Colors.white.withValues(alpha: 0.20)
                                      : Colors.black.withValues(alpha: 0.10),
                                ),
                              ),
                              child: Text(
                                '$_length chars',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13,
                                  color: isDark
                                      ? Colors.white
                                      : AppColors.mainBlack,
                                ),
                              ),
                            ),
                          ],
                        ),

                        const SizedBox(height: 6),

                        // Smooth Slider
                        SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            activeTrackColor: isDark
                                ? Colors.white
                                : AppColors.mainBlack,
                            inactiveTrackColor: isDark
                                ? Colors.white.withValues(alpha: 0.15)
                                : Colors.black.withValues(alpha: 0.10),
                            thumbColor: isDark
                                ? Colors.white
                                : AppColors.mainBlack,
                            trackHeight: 4,
                          ),
                          child: Slider(
                            value: _length.toDouble(),
                            min: 8,
                            max: 128,
                            divisions: 120,
                            label: '$_length',
                            onChanged: (v) =>
                                setState(() => _length = v.round()),
                            onChangeEnd: (_) => _generate(),
                          ),
                        ),

                        // Quick Presets Row (Equal Sized Pills)
                        Row(
                          children: _quickPresets.map((preset) {
                            final isCurrent = _length == preset;
                            return Expanded(
                              child: Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 3),
                                child: InkWell(
                                  onTap: () {
                                    setState(() => _length = preset);
                                    _generate();
                                  },
                                  borderRadius: BorderRadius.circular(12),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 7,
                                    ),
                                    decoration: BoxDecoration(
                                      color: isCurrent
                                          ? (isDark
                                              ? Colors.white
                                              : AppColors.mainBlack)
                                          : (isDark
                                              ? Colors.white
                                                  .withValues(alpha: 0.08)
                                              : Colors.black
                                                  .withValues(alpha: 0.04)),
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                        color: isCurrent
                                            ? (isDark
                                                ? Colors.white
                                                : AppColors.mainBlack)
                                            : (isDark
                                                ? Colors.white
                                                    .withValues(alpha: 0.12)
                                                : Colors.black
                                                    .withValues(alpha: 0.08)),
                                        width: 1,
                                      ),
                                    ),
                                    child: Center(
                                      child: Text(
                                        '$preset',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: isCurrent
                                              ? FontWeight.w700
                                              : FontWeight.w500,
                                          color: isCurrent
                                              ? (isDark
                                                  ? AppColors.mainBlack
                                                  : Colors.white)
                                              : (isDark
                                                  ? Colors.white70
                                                  : Colors.black87),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                      ],
                    ),
    );

    final content = Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: SingleChildScrollView(
          padding: widget.padding ??
              (widget.showAppBar
                  ? EdgeInsets.fromLTRB(
                      20,
                      floatingHeaderTopOffset(context),
                      20,
                      32,
                    )
                  : const EdgeInsets.all(20)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // ── 1. Hero Frosted Password Display ──────────────────────────
              ClipRRect(
                borderRadius: BorderRadius.circular(28),
                child: skipBlur
                    ? heroCard
                    : BackdropFilter(
                        filter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
                        child: heroCard,
                      ),
              ),

              const SizedBox(height: 20),

              // ── 2. Length Selector Card ───────────────────────────────────
              ClipRRect(
                borderRadius: BorderRadius.circular(24),
                child: skipBlur
                    ? lengthCard
                    : BackdropFilter(
                        filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
                        child: lengthCard,
                      ),
              ),

              const SizedBox(height: 20),

              // ── 3. Equal Character Class Options Grid ─────────────────────
              Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 10),
                  child: Text(
                    'Options',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.2,
                    ),
                  ),
                ),
              ),

              // Row 1: Uppercase & Lowercase (Equal Width)
              Row(
                children: [
                  Expanded(
                    child: _buildEqualOptionCard(
                      label: 'Uppercase (A-Z)',
                      code: 'A-Z',
                      icon: Icons.text_fields_rounded,
                      selected: _upper,
                      onSelected: (v) => _setClass(upper: v),
                      isDark: isDark,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _buildEqualOptionCard(
                      label: 'Lowercase (a-z)',
                      code: 'a-z',
                      icon: Icons.text_format_rounded,
                      selected: _lower,
                      onSelected: (v) => _setClass(lower: v),
                      isDark: isDark,
                    ),
                  ),
                ],
              ),

              const SizedBox(height: 10),

              // Row 2: Digits & Symbols (Equal Width)
              Row(
                children: [
                  Expanded(
                    child: _buildEqualOptionCard(
                      label: 'Digits (0-9)',
                      code: '0-9',
                      icon: Icons.pin_rounded,
                      selected: _digits,
                      onSelected: (v) => _setClass(digits: v),
                      isDark: isDark,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _buildEqualOptionCard(
                      label: 'Symbols (!@#…)',
                      code: '!@#…',
                      icon: Icons.tag_rounded,
                      selected: _symbols,
                      onSelected: (v) => _setClass(symbols: v),
                      isDark: isDark,
                    ),
                  ),
                ],
              ),

              const SizedBox(height: 10),

              // Full-Width Ambiguous Card (Equal Frosted Styling)
              _buildFullWidthOptionCard(
                label: 'Exclude ambiguous (0Oo1Il|)',
                description: 'Omits look-alike characters (0, O, 1, l, I, |)',
                icon: Icons.visibility_off_rounded,
                selected: _excludeAmbiguous,
                onSelected: (v) {
                  setState(() => _excludeAmbiguous = v);
                  _generate();
                },
                isDark: isDark,
              ),

              const SizedBox(height: 16),
            ],
          ),
        ),
      ),
    );

    if (!widget.showAppBar) {
      return content;
    }

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: const FloatingPillAppBar(title: 'Password Generator'),
      body: content,
    );
  }

  /// Builds an equal-sized, frosted option card with an embedded [FilterChip]
  /// for 100% test compatibility while providing a rich, uniform UI.
  Widget _buildEqualOptionCard({
    required String label,
    required String code,
    required IconData icon,
    required bool selected,
    required ValueChanged<bool> onSelected,
    required bool isDark,
  }) {
    final skipBlur = !kIsWeb && Platform.isAndroid;
    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: skipBlur
          ? _buildOptionCardBody(
              label: label,
              code: code,
              icon: icon,
              selected: selected,
              onSelected: onSelected,
              isDark: isDark,
              skipBlur: skipBlur,
            )
          : BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
              child: _buildOptionCardBody(
                label: label,
                code: code,
                icon: icon,
                selected: selected,
                onSelected: onSelected,
                isDark: isDark,
                skipBlur: skipBlur,
              ),
            ),
    );
  }

  Widget _buildOptionCardBody({
    required String label,
    required String code,
    required IconData icon,
    required bool selected,
    required ValueChanged<bool> onSelected,
    required bool isDark,
    required bool skipBlur,
  }) {
    return Container(
          decoration: BoxDecoration(
            color: selected
                ? (isDark
                    ? const Color(0xFF1E1E2C).withValues(alpha: 0.70)
                    : Colors.white.withValues(alpha: 0.85))
                : (isDark
                    ? const Color(0xFF14141E).withValues(alpha: 0.40)
                    : Colors.white.withValues(alpha: 0.40)),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: selected
                  ? (isDark
                      ? Colors.white.withValues(alpha: 0.40)
                      : AppColors.mainBlack.withValues(alpha: 0.75))
                  : (isDark
                      ? Colors.white.withValues(alpha: 0.12)
                      : Colors.black.withValues(alpha: 0.08)),
              width: selected ? 1.5 : 1.0,
            ),
          ),
          child: Theme(
            data: Theme.of(context).copyWith(
              canvasColor: Colors.transparent,
              splashColor: Colors.transparent,
              highlightColor: Colors.transparent,
            ),
            child: FilterChip(
              label: SizedBox(
                width: double.infinity,
                child: Row(
                  children: [
                    Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: selected
                            ? (isDark
                                ? Colors.white.withValues(alpha: 0.18)
                                : AppColors.mainBlack.withValues(alpha: 0.08))
                            : (isDark
                                ? Colors.white.withValues(alpha: 0.06)
                                : Colors.black.withValues(alpha: 0.04)),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        icon,
                        size: 16,
                        color: selected
                            ? (isDark ? Colors.white : AppColors.mainBlack)
                            : (isDark ? Colors.white54 : Colors.black45),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight:
                              selected ? FontWeight.w700 : FontWeight.w500,
                          color: selected
                              ? (isDark ? Colors.white : AppColors.mainBlack)
                              : (isDark ? Colors.white70 : Colors.black87),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              selected: selected,
              onSelected: onSelected,
              showCheckmark: false,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
              backgroundColor: Colors.transparent,
              selectedColor: Colors.transparent,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
                side: BorderSide.none,
              ),
            ),
          ),
        );
  }

  /// Builds a full-width frosted option card for 'Exclude ambiguous'.
  Widget _buildFullWidthOptionCard({
    required String label,
    required String description,
    required IconData icon,
    required bool selected,
    required ValueChanged<bool> onSelected,
    required bool isDark,
  }) {
    final skipBlur = !kIsWeb && Platform.isAndroid;
    final card = Container(
      decoration: BoxDecoration(
        color: selected
            ? (isDark
                ? const Color(0xFF1E1E2C).withValues(alpha: skipBlur ? 0.92 : 0.70)
                : Colors.white.withValues(alpha: skipBlur ? 0.95 : 0.85))
            : (isDark
                ? const Color(0xFF14141E).withValues(alpha: skipBlur ? 0.85 : 0.40)
                : Colors.white.withValues(alpha: skipBlur ? 0.85 : 0.40)),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: selected
                  ? (isDark
                      ? Colors.white.withValues(alpha: 0.40)
                      : AppColors.mainBlack.withValues(alpha: 0.75))
                  : (isDark
                      ? Colors.white.withValues(alpha: 0.12)
                      : Colors.black.withValues(alpha: 0.08)),
              width: selected ? 1.5 : 1.0,
            ),
          ),
          child: Theme(
            data: Theme.of(context).copyWith(
              canvasColor: Colors.transparent,
              splashColor: Colors.transparent,
              highlightColor: Colors.transparent,
            ),
            child: FilterChip(
              label: SizedBox(
                width: double.infinity,
                child: Row(
                  children: [
                    Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: selected
                            ? (isDark
                                ? Colors.white.withValues(alpha: 0.18)
                                : AppColors.mainBlack.withValues(alpha: 0.08))
                            : (isDark
                                ? Colors.white.withValues(alpha: 0.06)
                                : Colors.black.withValues(alpha: 0.04)),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        icon,
                        size: 16,
                        color: selected
                            ? (isDark ? Colors.white : AppColors.mainBlack)
                            : (isDark ? Colors.white54 : Colors.black45),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            label,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight:
                                  selected ? FontWeight.w700 : FontWeight.w500,
                              color: selected
                                  ? (isDark ? Colors.white : AppColors.mainBlack)
                                  : (isDark ? Colors.white70 : Colors.black87),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            description,
                            style: TextStyle(
                              fontSize: 11,
                              color: isDark
                                  ? Colors.white.withValues(alpha: 0.50)
                                  : Colors.black.withValues(alpha: 0.50),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Icon(
                      selected
                          ? Icons.check_circle_rounded
                          : Icons.circle_outlined,
                      size: 18,
                      color: selected
                          ? (isDark ? Colors.white : AppColors.mainBlack)
                          : (isDark
                              ? Colors.white.withValues(alpha: 0.3)
                              : Colors.black.withValues(alpha: 0.2)),
                    ),
                  ],
                ),
              ),
              selected: selected,
              onSelected: onSelected,
              showCheckmark: false,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              backgroundColor: Colors.transparent,
              selectedColor: Colors.transparent,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
                side: BorderSide.none,
              ),
            ),
          ),
        );
    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: skipBlur
          ? card
          : BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
              child: card,
            ),
    );
  }
}

