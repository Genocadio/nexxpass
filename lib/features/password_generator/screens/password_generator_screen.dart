import 'package:flutter/material.dart';

import '../../../core/rust/api/core.dart' as rust;
import '../../../services/vault_service.dart';
import '../../../services/clipboard_service.dart';
import '../../../app/tokens.dart';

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
        // Never put an error message where the password goes: the Copy
        // button must not be able to put "Error generating password" on the
        // clipboard as if it were a real credential.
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final content = SingleChildScrollView(
      padding: widget.padding ?? const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Generated password display ────────────────────────────────────
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest,
              borderRadius: AppRadius.radiusLg,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: _loading
                          ? const Center(child: CircularProgressIndicator())
                          : _error != null
                          ? Text(
                              _error!,
                              style: TextStyle(
                                color: theme.colorScheme.error,
                                fontSize: 14,
                              ),
                            )
                          : Text(
                              _generated,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 18,
                                letterSpacing: 1.2,
                              ),
                            ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                // A Wrap rather than a Row: centred when the two fit side by
                // side, and stacked instead of overflowing on a narrow phone.
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed:
                          _loading || _error != null || _generated.isEmpty
                          ? null
                          : _copyPassword,
                      icon: const Icon(Icons.copy),
                      label: const Text('Copy'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _loading ? null : _generate,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Regenerate'),
                    ),
                  ],
                ),
                if (_copyConfirmation != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _copyConfirmation!,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.secondary,
                    ),
                  ),
                ],
              ],
            ),
          ),

          const SizedBox(height: 24),
          Text('Options', style: theme.textTheme.titleMedium),
          const SizedBox(height: 12),

          // ── Length slider ─────────────────────────────────────────────────
          Row(
            children: [
              const Text('Length:'),
              const SizedBox(width: 8),
              Text(
                '$_length',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ],
          ),
          Slider(
            value: _length.toDouble(),
            min: 8,
            max: 128,
            divisions: 120,
            label: '$_length',
            onChanged: (v) => setState(() => _length = v.round()),
            onChangeEnd: (_) => _generate(),
          ),

          const SizedBox(height: 8),

          // ── Character class toggles ───────────────────────────────────────
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              FilterChip(
                label: const Text('Uppercase (A-Z)'),
                selected: _upper,
                onSelected: (v) => _setClass(upper: v),
              ),
              FilterChip(
                label: const Text('Lowercase (a-z)'),
                selected: _lower,
                onSelected: (v) => _setClass(lower: v),
              ),
              FilterChip(
                label: const Text('Digits (0-9)'),
                selected: _digits,
                onSelected: (v) => _setClass(digits: v),
              ),
              FilterChip(
                label: const Text('Symbols (!@#…)'),
                selected: _symbols,
                onSelected: (v) => _setClass(symbols: v),
              ),
              FilterChip(
                label: const Text('Exclude ambiguous (0Oo1Il|)'),
                selected: _excludeAmbiguous,
                onSelected: (v) {
                  setState(() => _excludeAmbiguous = v);
                  _generate();
                },
              ),
            ],
          ),
        ],
      ),
    );

    if (!widget.showAppBar) {
      return content;
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Password Generator')),
      body: content,
    );
  }
}
