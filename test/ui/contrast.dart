import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Minimum contrast for body text. WCAG AA asks 4.5:1 for small text and 3:1
/// for large; secondary labels in this app sit between, so the audit flags
/// anything under [minSmall] / [minLarge].
const double minSmall = 4.5;
const double minLarge = 3.0;

double _lum(Color c) {
  double ch(double v) =>
      v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
}

double contrastRatio(Color a, Color b) {
  final la = _lum(a), lb = _lum(b);
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

Color _over(Color top, Color bottom) {
  final a = top.a;
  if (a >= 1) return top;
  return Color.from(
    alpha: 1,
    red: top.r * a + bottom.r * (1 - a),
    green: top.g * a + bottom.g * (1 - a),
    blue: top.b * a + bottom.b * (1 - a),
  );
}

/// Colours painted behind [node], innermost first, until an opaque one.
List<Color> _backgrounds(RenderObject node) {
  final layers = <Color>[];
  RenderObject? cur = node.parent;
  while (cur != null) {
    Color? c;
    if (cur is RenderDecoratedBox &&
        cur.position == DecorationPosition.background) {
      final d = cur.decoration;
      if (d is BoxDecoration) {
        c = d.color;
        if (c == null && d.gradient != null) {
          final cs = d.gradient!.colors;
          c = cs[cs.length ~/ 2];
        }
      } else if (d is ShapeDecoration) {
        c = d.color;
      }
    } else if (cur is RenderPhysicalShape) {
      c = cur.color;
    } else if (cur is RenderPhysicalModel) {
      c = cur.color;
    } else if (cur.runtimeType.toString() == '_RenderColoredBox') {
      c = (cur as dynamic).color as Color;
    }
    if (c != null && c.a > 0) {
      layers.add(c);
      if (c.a >= 0.999) break;
    }
    cur = cur.parent;
  }
  return layers;
}

bool _hidden(RenderObject node) {
  RenderObject? cur = node;
  while (cur != null) {
    if (cur is RenderOffstage && cur.offstage) return true;
    if (cur is RenderOpacity && cur.opacity < 0.05) return true;
    if (cur is RenderAnimatedOpacity && cur.opacity.value < 0.05) return true;
    cur = cur.parent;
  }
  return false;
}

/// Every visible text run whose colour fails the contrast minimum.
List<String> auditContrast(WidgetTester tester) {
  final ctx = tester.element(find.byType(MaterialApp).first);
  final canvas = Theme.of(ctx).scaffoldBackgroundColor;
  final out = <String>{};
  final viewRect = Offset.zero & tester.view.physicalSize;

  // Walk elements, not the render tree: OverlayPortal content (tooltips,
  // menus, popovers) is not reachable through RenderObject.visitChildren.
  for (final node in tester.allRenderObjects) {
    if (node is! RenderParagraph || !node.hasSize || !node.attached) continue;
    if (_hidden(node)) continue;
    final topLeft = node.localToGlobal(Offset.zero);
    final onScreen = viewRect.overlaps(topLeft & node.size);
    if (onScreen && node.size.width > 1) _check(node, canvas, out);
  }
  return out.toList();
}

void _check(RenderParagraph p, Color canvas, Set<String> out) {
  final layers = _backgrounds(p);
  var bg = canvas;
  for (final c in layers.reversed) {
    bg = _over(c, bg);
  }
  p.text.visitChildren((span) {
    if (span is! TextSpan) return true;
    final text = span.text?.trim() ?? '';
    if (text.isEmpty) return true;
    final style = _resolved(p.text, span);
    final family = style?.fontFamily ?? '';
    final isIcon = family.contains('Icons') || family.contains('Material');
    final color = style?.color;
    if (color == null || color.a < 0.05) return true;
    final fg = _over(color, bg);
    final ratio = contrastRatio(fg, bg);
    final size = style?.fontSize ?? 14;
    final bold = (style?.fontWeight?.value ?? 400) >= 600;
    final large = size >= 18 || (size >= 14 && bold);
    // Icons are non-text UI: WCAG 1.4.11 asks 3:1.
    final min = isIcon || large ? minLarge : minSmall;
    if (ratio < min) {
      out.add(
        '  ${ratio.toStringAsFixed(2)}:1 ${isIcon ? 'icon U+${text.runes.first.toRadixString(16)}' : ''}"${text.length > 50 ? '${text.substring(0, 50)}…' : text}" '
        'fg=${_hex(color)} bg=${_hex(bg)}',
      );
    }
    return true;
  });
}

TextStyle? _resolved(InlineSpan root, TextSpan target) {
  TextStyle? found;
  void walk(InlineSpan s, TextStyle? inherited) {
    final merged = inherited == null
        ? s.style
        : (s.style == null ? inherited : inherited.merge(s.style));
    if (identical(s, target)) {
      found = merged;
      return;
    }
    if (s is TextSpan) {
      for (final c in s.children ?? const <InlineSpan>[]) {
        walk(c, merged);
        if (found != null) return;
      }
    }
  }

  walk(root, null);
  return found;
}

String _hex(Color c) =>
    '#${c.toARGB32().toRadixString(16).padLeft(8, '0').toUpperCase()}';
