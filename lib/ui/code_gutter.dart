import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import 'code_text.dart';
import 'common.dart';

/// Line numbers, and arrows that fold. The package has its own, but it lays
/// all of them out again after every key. This draws only what can be seen.
class CodeGutter extends StatelessWidget {
  const CodeGutter(
    this.text, {
    required this.scroll,
    required this.style,
    super.key,
  });

  final CodeText text;
  final ScrollController scroll;
  final TextStyle style;

  /// As the text field rounds it.
  static final lineHeight = () {
    final p = TextPainter(
      text: const TextSpan(text: ' ', style: mono),
      textDirection: TextDirection.ltr,
    );
    final h = p.preferredLineHeight;
    p.dispose();
    return h;
  }();

  /// The space above the first line.
  static const top = 16.0;
  static const _arrows = 16.0;

  void _tap(Offset at) {
    final shown = text.code.hiddenLineRanges.visibleLineNumbers;
    final row = (at.dy - top + scroll.offset) ~/ lineHeight;
    if (at.dy < top || row >= shown.length) return;
    final line = shown.elementAt(row);
    if (text.code.foldedBlocks.any((b) => b.firstLine == line)) {
      text.unfoldAt(line);
    } else {
      text.foldAt(line);
    }
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerSignal: (e) {
      if (e is! PointerScrollEvent) return;
      final p = scroll.position;
      p.jumpTo(
        (p.pixels + e.scrollDelta.dy).clamp(
          p.minScrollExtent,
          p.maxScrollExtent,
        ),
      );
    },
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: (d) => _tap(d.localPosition),
      child: ListenableBuilder(
        listenable: text,
        builder: (context, _) {
          final digits = max(3, '${text.code.lines.length}'.length);
          return CustomPaint(
            size: Size(
              12 + digits * style.fontSize! * .56 + _arrows + 4,
              double.infinity,
            ),
            painter: _Painter(this, text.code, scroll),
          );
        },
      ),
    ),
  );
}

class _Painter extends CustomPainter {
  _Painter(this.of, this.code, this.scroll) : super(repaint: scroll);
  final CodeGutter of;
  final Object code;
  final ScrollController scroll;

  @override
  void paint(Canvas canvas, Size size) {
    if (!scroll.hasClients) return;
    final c = of.text.code;
    final shown = c.hiddenLineRanges.visibleLineNumbers;
    final from = scroll.offset ~/ CodeGutter.lineHeight;
    final to = min(
      shown.length,
      ((scroll.offset + size.height) / CodeGutter.lineHeight).ceil() + 1,
    );
    final folded = {for (final b in c.foldedBlocks) b.firstLine};
    final foldable = {for (final b in c.foldableBlocks) b.firstLine};
    canvas.clipRect(
      Rect.fromLTRB(
        0,
        CodeGutter.top,
        size.width,
        size.height - CodeGutter.top,
      ),
    );
    final arrow = Paint()
      ..color = of.style.color!
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.3;
    for (var row = max(0, from); row < to; row++) {
      final line = shown.elementAt(row);
      final y = CodeGutter.top + row * CodeGutter.lineHeight - scroll.offset;
      final number = TextPainter(
        text: TextSpan(text: '${line + 1}', style: of.style),
        textDirection: TextDirection.ltr,
      )..layout();
      number.paint(
        canvas,
        Offset(
          size.width - CodeGutter._arrows - 4 - number.width,
          y + (CodeGutter.lineHeight - number.height) / 2,
        ),
      );
      number.dispose();
      final isFolded = folded.contains(line);
      if (!isFolded && !foldable.contains(line)) continue;
      final m = Offset(size.width - 11, y + CodeGutter.lineHeight / 2);
      canvas.drawPath(
        isFolded
            ? (Path()
                ..moveTo(m.dx - 2, m.dy - 4)
                ..lineTo(m.dx + 2, m.dy)
                ..lineTo(m.dx - 2, m.dy + 4))
            : (Path()
                ..moveTo(m.dx - 4, m.dy - 2)
                ..lineTo(m.dx, m.dy + 2)
                ..lineTo(m.dx + 4, m.dy - 2)),
        arrow,
      );
    }
  }

  @override
  bool shouldRepaint(_Painter old) =>
      !identical(old.code, code) || old.of.style != of.style;
}
