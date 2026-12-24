import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../app/tokens.dart';
import '../core/constants/settings_store.dart';

/// The 6-digit pairing code (protocol §14), shown as numbers ("123 456") or
/// as three emoji, one per pair of digits. Both forms carry the same code,
/// so two devices showing different forms still agree.
abstract final class PairingCode {
  /// 100 emoji, easy to tell apart and to name, without skin tones, flags
  /// or joined sequences that render differently across platforms.
  static const List<(String, String)> emoji = [
    ('🐶', 'dog'),
    ('🐱', 'cat'),
    ('🐭', 'mouse'),
    ('🐑', 'sheep'),
    ('🐰', 'rabbit'),
    ('🦊', 'fox'),
    ('🐻', 'bear'),
    ('🐼', 'panda'),
    ('🐨', 'koala'),
    ('🐯', 'tiger'),
    ('🦁', 'lion'),
    ('🐮', 'cow'),
    ('🐷', 'pig'),
    ('🐸', 'frog'),
    ('🐵', 'monkey'),
    ('🐔', 'chicken'),
    ('🐧', 'penguin'),
    ('🐦', 'bird'),
    ('🐫', 'camel'),
    ('🦆', 'duck'),
    ('🦉', 'owl'),
    ('🐴', 'horse'),
    ('🦄', 'unicorn'),
    ('🐝', 'bee'),
    ('🐛', 'caterpillar'),
    ('🦋', 'butterfly'),
    ('🐌', 'snail'),
    ('🐞', 'ladybug'),
    ('🐢', 'turtle'),
    ('🐍', 'snake'),
    ('🐙', 'octopus'),
    ('🦀', 'crab'),
    ('🐠', 'fish'),
    ('🐬', 'dolphin'),
    ('🐳', 'whale'),
    ('🦈', 'shark'),
    ('🐊', 'crocodile'),
    ('🦒', 'giraffe'),
    ('🐘', 'elephant'),
    ('🦔', 'hedgehog'),
    ('🌵', 'cactus'),
    ('🌲', 'tree'),
    ('🌴', 'palm'),
    ('🍀', 'clover'),
    ('🍁', 'leaf'),
    ('🍄', 'mushroom'),
    ('🌹', 'rose'),
    ('🌻', 'sunflower'),
    ('🌙', 'moon'),
    ('⭐', 'star'),
    ('🌈', 'rainbow'),
    ('🔥', 'fire'),
    ('💧', 'drop'),
    ('🌊', 'wave'),
    ('⚡', 'lightning'),
    ('🍎', 'apple'),
    ('🍐', 'pear'),
    ('🍊', 'orange'),
    ('🍋', 'lemon'),
    ('🍌', 'banana'),
    ('🍉', 'watermelon'),
    ('🍇', 'grapes'),
    ('🍓', 'strawberry'),
    ('🍒', 'cherries'),
    ('🍑', 'peach'),
    ('🍍', 'pineapple'),
    ('🥕', 'carrot'),
    ('🌽', 'corn'),
    ('🥑', 'avocado'),
    ('🍞', 'bread'),
    ('🧀', 'cheese'),
    ('🍕', 'pizza'),
    ('🍔', 'burger'),
    ('🍟', 'fries'),
    ('🍩', 'donut'),
    ('🍪', 'cookie'),
    ('🎂', 'cake'),
    ('🍫', 'chocolate'),
    ('🍿', 'popcorn'),
    ('☕', 'coffee'),
    ('⚽', 'football'),
    ('🏀', 'basketball'),
    ('🎈', 'balloon'),
    ('🎾', 'tennis'),
    ('🎲', 'dice'),
    ('🎸', 'guitar'),
    ('🎺', 'trumpet'),
    ('🎻', 'violin'),
    ('🥁', 'drum'),
    ('🚗', 'car'),
    ('🚲', 'bicycle'),
    ('🚀', 'rocket'),
    ('⛵', 'sailboat'),
    ('🚁', 'helicopter'),
    ('🔑', 'key'),
    ('🔔', 'bell'),
    ('🎁', 'gift'),
    ('💎', 'gem'),
    ('⏰', 'alarm clock'),
    ('🏠', 'house'),
  ];

  /// Whether this device shows codes as emoji; shared by every code on
  /// screen and remembered.
  static final ValueNotifier<bool> showEmoji = ValueNotifier(
    SettingsStore.pairingCodeEmoji,
  );

  static void setShowEmoji(bool value) {
    SettingsStore.pairingCodeEmoji = value;
    showEmoji.value = value;
  }

  static List<int> _groups(String code) => [
    int.parse(code.substring(0, 2)),
    int.parse(code.substring(2, 4)),
    int.parse(code.substring(4, 6)),
  ];

  static String digits(String code) =>
      '${code.substring(0, 3)} ${code.substring(3, 6)}';

  static List<String> emojiOf(String code) => [
    for (final g in _groups(code)) emoji[g].$1,
  ];

  /// Words for screen readers and for reading the code aloud.
  static String spoken(String code, {required bool asEmoji}) => asEmoji
      ? [for (final g in _groups(code)) emoji[g].$2].join(', ')
      : code.split('').join(' ');

  /// Two decoys for [code]: every emoji (each pair of digits) differs from
  /// the code's and from the other decoy's, so no choice is a near miss.
  static List<String> decoys(String code, {Random? random}) {
    final rng = random ?? Random.secure();
    final real = _groups(code);
    final out = <List<int>>[];
    for (var d = 0; d < 2; d++) {
      final groups = <int>[];
      for (var i = 0; i < 3; i++) {
        int g;
        do {
          g = rng.nextInt(100);
        } while (g == real[i] || out.any((o) => o[i] == g));
        groups.add(g);
      }
      out.add(groups);
    }
    return [
      for (final o in out) o.map((g) => g.toString().padLeft(2, '0')).join(),
    ];
  }
}

/// A pairing code in this device's chosen form.
class PairingCodeView extends StatelessWidget {
  const PairingCodeView(this.code, {super.key, this.size = 28, this.color});

  final String code;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ValueListenableBuilder<bool>(
      valueListenable: PairingCode.showEmoji,
      builder: (context, asEmoji, _) => Semantics(
        label: PairingCode.spoken(code, asEmoji: asEmoji),
        excludeSemantics: true,
        child: asEmoji
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final (i, e) in PairingCode.emojiOf(code).indexed) ...[
                    if (i > 0) SizedBox(width: size * 0.45),
                    Text(
                      e,
                      style: TextStyle(fontSize: size * 1.05, height: 1.2),
                    ),
                  ],
                ],
              )
            : Text(
                PairingCode.digits(code),
                style: TextStyle(
                  fontSize: size,
                  height: 1.2,
                  fontWeight: FontWeight.w700,
                  letterSpacing: size * 0.12,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: color ?? theme.colorScheme.onSurface,
                ),
              ),
      ),
    );
  }
}

/// "123 · 😀": switches every code on screen between numbers and emoji.
class PairingCodeStyleSwitch extends StatelessWidget {
  const PairingCodeStyleSwitch({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ValueListenableBuilder<bool>(
      valueListenable: PairingCode.showEmoji,
      builder: (context, asEmoji, _) {
        Widget option(String label, String tooltip, bool emoji) {
          final selected = asEmoji == emoji;
          return Tooltip(
            message: tooltip,
            child: InkWell(
              borderRadius: AppRadius.radiusNested,
              onTap: selected ? null : () => PairingCode.setShowEmoji(emoji),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 150),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  borderRadius: AppRadius.radiusNested,
                  color: selected
                      ? theme.colorScheme.onSurface.withValues(alpha: 0.08)
                      : Colors.transparent,
                ),
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: theme.colorScheme.onSurface.withValues(
                      alpha: selected ? 0.9 : 0.45,
                    ),
                  ),
                ),
              ),
            ),
          );
        }

        return Container(
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            borderRadius: AppRadius.radiusXs,
            border: Border.all(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.1),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              option('123', 'Show numbers', false),
              option('😀', 'Show emoji', true),
            ],
          ),
        );
      },
    );
  }
}

/// The code on one card, for the new device: what to look for on the
/// other screen.
class PairingCodeCard extends StatelessWidget {
  const PairingCodeCard(this.code, {super.key, this.caption});

  final String code;
  final String? caption;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          decoration: BoxDecoration(
            borderRadius: AppRadius.radiusMd,
            color: theme.colorScheme.onSurface.withValues(alpha: 0.04),
            border: Border.all(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.08),
            ),
          ),
          child: Center(child: PairingCodeView(code, size: 30)),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: Text(
                caption ?? 'Tap this code on your other device',
                style: TextStyle(
                  fontSize: 12.5,
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                ),
              ),
            ),
            const PairingCodeStyleSwitch(),
          ],
        ),
      ],
    );
  }
}

/// For the device that approves: three codes, one of them right, and
/// "None of these". Tapping is the approval, so nobody approves without
/// actually comparing the screens. [onPicked] gets whether the pick was
/// the real code (false for a wrong code and for "None of these").
class PairingCodeChoices extends StatefulWidget {
  const PairingCodeChoices({
    super.key,
    required this.code,
    required this.onPicked,
    this.enabled = true,
    this.random,
  });

  final String code;
  final ValueChanged<bool> onPicked;
  final bool enabled;

  @visibleForTesting
  final Random? random;

  @override
  State<PairingCodeChoices> createState() => _PairingCodeChoicesState();
}

class _PairingCodeChoicesState extends State<PairingCodeChoices> {
  late List<String> _options;

  @override
  void initState() {
    super.initState();
    _shuffle();
  }

  @override
  void didUpdateWidget(PairingCodeChoices old) {
    super.didUpdateWidget(old);
    if (old.code != widget.code) _shuffle();
  }

  void _shuffle() {
    final rng = widget.random ?? Random.secure();
    _options = [widget.code, ...PairingCode.decoys(widget.code, random: rng)]
      ..shuffle(rng);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final border = theme.colorScheme.onSurface.withValues(alpha: 0.12);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, option) in _options.indexed) ...[
          if (i > 0) const SizedBox(height: 8),
          Material(
            color: Colors.transparent,
            child: InkWell(
              key: ValueKey('pairing-choice-$option'),
              borderRadius: AppRadius.radiusSm,
              onTap: widget.enabled
                  ? () => widget.onPicked(option == widget.code)
                  : null,
              child: Ink(
                height: 58,
                decoration: BoxDecoration(
                  borderRadius: AppRadius.radiusSm,
                  border: Border.all(color: border),
                ),
                child: Center(child: PairingCodeView(option, size: 22)),
              ),
            ),
          ),
        ],
        const SizedBox(height: 6),
        Row(
          children: [
            TextButton(
              onPressed: widget.enabled ? () => widget.onPicked(false) : null,
              child: const Text('None of these'),
            ),
            const Spacer(),
            const PairingCodeStyleSwitch(),
          ],
        ),
      ],
    );
  }
}
