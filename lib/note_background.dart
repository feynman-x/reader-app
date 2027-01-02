import 'dart:math' as math;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';

import 'ink.dart';

void paintNoteBackground(Canvas canvas, Rect rect, NoteBackground style, Color paper, Color accent,
    {bool thumbnail = false}) {
  final dark = paper.computeLuminance() < .3;
  final fill = switch (style) {
    NoteBackground.yellow => dark ? const Color(0xff514526) : const Color(0xffffefaf),
    NoteBackground.floating => dark ? const Color(0xff37413b) : Colors.white,
    _ => paper,
  };
  final shape = RRect.fromRectAndRadius(rect, Radius.circular(thumbnail ? 3 : 6));
  if (style == NoteBackground.floating) {
    canvas.drawRRect(shape.shift(Offset(0, thumbnail ? 2 : 3)), Paint()
      ..color = Colors.black.withValues(alpha: dark ? .5 : .23)
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, thumbnail ? 2 : 4));
  }
  canvas.drawRRect(shape, Paint()..color = fill);
  if (style == NoteBackground.sketch) {
    final w = rect.width, h = rect.height;
    final r = math.min(6.0, rect.shortestSide / 4);
    final edge = Path()
      ..moveTo(r, 0)
      ..cubicTo(w * .33, -2, w * .61, 2, w - r, 0)
      ..quadraticBezierTo(w + 1, 0, w, r)
      ..cubicTo(w - 1, h * .4, w + 2, h * .7, w, h - r)
      ..quadraticBezierTo(w, h, w - r, h)
      ..cubicTo(w * .7, h + 2, w * .4, h - 2, r, h)
      ..quadraticBezierTo(0, h, 0, h - r)
      ..cubicTo(-2, h * .7, 1, h * .36, 0, r)
      ..quadraticBezierTo(0, -1, r * 2, 1);
    canvas.drawPath(edge.shift(rect.topLeft), Paint()
      ..style = PaintingStyle.stroke..strokeWidth = 1.2..color = accent);
  } else if (thumbnail && style == NoteBackground.paper) {
    canvas.drawRRect(shape, Paint()..style = PaintingStyle.stroke..color = accent.withValues(alpha: .4));
  }
}

class NoteBackgroundBar extends StatelessWidget {
  final Rect frame;
  final NoteBackground? selected;
  final ValueChanged<NoteBackground> onSelect;

  const NoteBackgroundBar({super.key, required this.frame, required this.selected, required this.onSelect});

  static const _names = ['纸张同色', '淡黄便签', '悬浮纸片', '手绘边缘'];

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return LayoutBuilder(builder: (_, constraints) {
      if (constraints.maxWidth < 48 || constraints.maxHeight < 56) return const SizedBox.shrink();
      final width = math.min(176.0, constraints.maxWidth - 8);
      const height = 48.0;
      final left = (frame.right - width).clamp(4.0, constraints.maxWidth - width - 4);
      final top = frame.top > height + 14 ? frame.top - height - 10 : frame.bottom + 10;
      return Stack(alignment: Alignment.topLeft, children: [
        Positioned(left: left, top: top.clamp(4.0, constraints.maxHeight - height - 4),
          width: width, height: height, child: Material(
            color: colors.surface, elevation: 4, borderRadius: BorderRadius.circular(14),
            child: Row(children: [
              for (final style in NoteBackground.values)
                Expanded(child: Tooltip(message: _names[style.index], child: Semantics(
                  selected: selected == style,
                  child: GestureDetector(
                    supportedDevices: const {PointerDeviceKind.touch},
                    behavior: HitTestBehavior.opaque,
                    onTap: () => onSelect(style),
                    child: Center(child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: selected == style ? colors.primary.withValues(alpha: .12) : null,
                        border: selected == style ? Border.all(color: colors.primary, width: 1.5) : null,
                        borderRadius: BorderRadius.circular(9)),
                      child: CustomPaint(size: const Size(38, 38),
                          painter: _Swatch(style, colors.surface, colors.primary)),
                    )),
                  ),
                ))),
            ]),
          )),
      ]);
    });
  }
}

class _Swatch extends CustomPainter {
  final NoteBackground style;
  final Color paper, accent;
  _Swatch(this.style, this.paper, this.accent);

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromCenter(center: size.center(Offset.zero), width: 25, height: 20);
    paintNoteBackground(canvas, rect, style, paper, accent, thumbnail: true);
    final pen = Paint()..color = accent..strokeWidth = 1.4..strokeCap = StrokeCap.round;
    canvas.drawLine(rect.topLeft + const Offset(5, 8), rect.topLeft + const Offset(19, 7), pen);
    canvas.drawLine(rect.topLeft + const Offset(5, 13), rect.topLeft + const Offset(15, 12), pen);
  }

  @override
  bool shouldRepaint(_Swatch old) => old.style != style || old.paper != paper || old.accent != accent;
}
