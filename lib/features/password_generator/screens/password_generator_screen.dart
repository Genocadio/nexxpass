import 'package:flutter/material.dart';
import '../../../core/rust/api/core.dart' as rust;
import '../../../services/vault_service.dart';
import '../../../services/clipboard_service.dart';

class PasswordGeneratorScreen extends StatefulWidget {
  const PasswordGeneratorScreen({super.key});

  @override
  State<PasswordGeneratorScreen> createState() => _PasswordGeneratorScreenState();
}

class _PasswordGeneratorScreenState extends State<PasswordGeneratorScreen> {
  int _length = 20;
  bool _upper = true, _lower = true, _digits = true, _symbols = true;
  bool _excludeAmbiguous = false;
  String _generated = '';
  bool _loading = false;
  String? _copyConfirmation;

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
          useUppercase: _upper,
          useLowercase: _lower,
          useDigits: _digits,
          useSymbols: _symbols,
          excludeAmbiguous: _excludeAmbiguous,
        ),
      );
      if (mounted) setState(() { _generated = pw; _loading = false; });
    } catch (e) {
      if (mounted) {
        final msg = e.toString().contains('character class')
            ? 'Enable at least one character class.'
            : 'Error generating password';
        setState(() { _generated = msg; _loading = false; });
      }
    }
  }

  void _copyPassword() {
    if (_generated.isEmpty) return;
    final timeout = ClipboardService.instance.copyWithAutoClear(_generated);
    setState(() => _copyConfirmation =
        'Copied. Clipboard clears in ${timeout.inSeconds}s.');
    Future.delayed(const Duration(seconds: 4),
        () { if (mounted) setState(() => _copyConfirmation = null); });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Password Generator')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── Generated password display ────────────────────────────────────
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: _loading
                            ? const Center(child: CircularProgressIndicator())
                            : Text(
                                _generated,
                                style: const TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize: 18,
                                    letterSpacing: 1.2),
                              ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      FilledButton.icon(
                        onPressed: _loading ? null : _copyPassword,
                        icon: const Icon(Icons.copy),
                        label: const Text('Copy'),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        onPressed: _loading ? null : _generate,
                        icon: const Icon(Icons.refresh),
                        label: const Text('Regenerate'),
                      ),
                    ],
                  ),
                  if (_copyConfirmation != null) ...[
                    const SizedBox(height: 8),
                    Text(_copyConfirmation!,
                        style: TextStyle(
                            fontSize: 12,
                            color: theme.colorScheme.secondary)),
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
                Text('$_length', style: const TextStyle(fontWeight: FontWeight.bold)),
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
                  onSelected: (v) { setState(() => _upper = v); _generate(); },
                ),
                FilterChip(
                  label: const Text('Lowercase (a-z)'),
                  selected: _lower,
                  onSelected: (v) { setState(() => _lower = v); _generate(); },
                ),
                FilterChip(
                  label: const Text('Digits (0-9)'),
                  selected: _digits,
                  onSelected: (v) { setState(() => _digits = v); _generate(); },
                ),
                FilterChip(
                  label: const Text('Symbols (!@#…)'),
                  selected: _symbols,
                  onSelected: (v) { setState(() => _symbols = v); _generate(); },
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
      ),
    );
  }
}
