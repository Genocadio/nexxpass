import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../app/tokens.dart';

/// The pairing code (protocol §14) as people compare it: one number or one
/// emoji, picked out of three on the approving device.
abstract final class PairingCode {
  /// 100 emoji, easy to tell apart and to name, without skin tones, flags
  /// or joined sequences that render differently across platforms; the
  /// code's last two digits pick one.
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

  /// The code as both devices show it: one emoji or a number from 0 to 99,
  /// like a sign-in number match. Which of the two is decided by the code
  /// itself, so every device in the pairing shows the same form without any
  /// setting. The protocol's 6-digit code (§14) is unchanged.
  static bool isEmoji(String code) => (int.parse(code) ~/ 100).isOdd;

  static int _value(String code) => int.parse(code) % 100;

  static String shown(String code) =>
      isEmoji(code) ? emoji[_value(code)].$1 : '${_value(code)}';

  /// Words for screen readers and for reading the code aloud.
  static String spoken(String code) =>
      isEmoji(code) ? emoji[_value(code)].$2 : '${_value(code)}';

  /// Two decoys for [code], in the same form, each showing something other
  /// than the code and the other decoy.
  static List<String> decoys(String code, {Random? random}) {
    final rng = random ?? Random.secure();
    final form = int.parse(code) ~/ 100;
    final taken = {_value(code)};
    final out = <String>[];
    while (out.length < 2) {
      final v = rng.nextInt(100);
      if (!taken.add(v)) continue;
      out.add((form * 100 + v).toString().padLeft(6, '0'));
    }
    return out;
  }
}

/// A pairing code as both devices show it.
class PairingCodeView extends StatelessWidget {
  const PairingCodeView(this.code, {super.key, this.size = 28, this.color});

  final String code;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final asEmoji = PairingCode.isEmoji(code);
    return Semantics(
      label: PairingCode.spoken(code),
      excludeSemantics: true,
      child: Text(
        PairingCode.shown(code),
        style: asEmoji
            ? TextStyle(fontSize: size * 1.25, height: 1.2)
            : TextStyle(
                fontSize: size * 1.15,
                height: 1.2,
                fontWeight: FontWeight.w700,
                fontFeatures: const [FontFeature.tabularFigures()],
                color: color ?? theme.colorScheme.onSurface,
              ),
      ),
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
        Text(
          caption ?? 'Tap this on your other device',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 12.5,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

/// For the device that approves: three numbers or three emoji, one of them right, and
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
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: widget.enabled ? () => widget.onPicked(false) : null,
            child: const Text('None of these'),
          ),
        ),
      ],
    );
  }
}
