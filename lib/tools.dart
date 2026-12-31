import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';

import 'ink.dart';

const jade = Color(0xff176958);
const papers = [Color(0xfffaf9f5), Color(0xfff4ead5), Color(0xffe4efE6), Color(0xff202724)];
const inkColors = [Color(0xff242d32), Color(0xffd35645), Color(0xff376ac9), Color(0xff21856a)];
const highlights = [Color(0xfff3c431), Color(0xfffd8979), Color(0xff64a1ff), Color(0xff4dc49b)];

class Brush {
  Tool tool = Tool.pen;
  int pen = 0, marker = 0;
  int penSize = 1, markerSize = 1;
  bool get highlighting => tool == Tool.marker;
  List<Color> get colors => highlighting ? highlights : inkColors;
  int get index => highlighting ? marker : pen;
  int get thickness => highlighting ? markerSize : penSize;
  Color get color => colors[index];
  double get width => highlighting
      ? [10.0, 16.0, 24.0][markerSize] : [1.2, 2.2, 3.8][penSize];
}

class _BarLayout extends SingleChildLayoutDelegate {
  final Offset position;
  _BarLayout(this.position);

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) => Offset(
    (position.dx * size.width - childSize.width / 2).clamp(0.0, size.width - childSize.width),
    (position.dy * size.height - childSize.height / 2).clamp(0.0, size.height - childSize.height),
  );

  @override
  bool shouldRelayout(_BarLayout old) => position != old.position;
}

class PenBar extends StatefulWidget {
  const PenBar(this.brush, {super.key, required this.change, this.undo, this.redo,
    required this.position, required this.onMoved, required this.collapsed, required this.toggleCollapsed});
  final Offset position;
  final ValueChanged<Offset> onMoved;
  final bool collapsed;
  final VoidCallback toggleCollapsed;
  final Brush brush;
  final VoidCallback change;
  final VoidCallback? undo, redo;

  @override
  State<PenBar> createState() => _PenBarState();
}

class _PenBarState extends State<PenBar> {
  Offset? _drag;
  late Offset _pointer;
  final _bar = GlobalKey();

  Widget _grip(Widget child) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    dragStartBehavior: DragStartBehavior.down,
    onTap: widget.collapsed ? widget.toggleCollapsed : null,
    onPanDown: (event) => _pointer = event.globalPosition,
    onPanUpdate: (event) {
      final size = context.size!;
      final bar = _bar.currentContext!.size!;
      final origin = _BarLayout(_drag ?? widget.position).getPositionForChild(size, bar);
      // FittedBox scales local deltas on narrow screens.
      final center = bar.center(origin) + (event.globalPosition - _pointer);
      _pointer = event.globalPosition;
      setState(() => _drag = Offset(
        center.dx.clamp(bar.width / 2, size.width - bar.width / 2) / size.width,
        center.dy.clamp(bar.height / 2, size.height - bar.height / 2) / size.height,
      ));
    },
    onPanCancel: () {
      if (_drag != null) setState(() => _drag = null);
    },
    onPanEnd: (_) {
      if (_drag != null) widget.onMoved(_drag!);
      _drag = null;
    },
    child: child,
  );

  @override
  Widget build(BuildContext context) {
    final brush = widget.brush;
    final night = Theme.of(context).brightness == Brightness.dark;
    final accent = night ? const Color(0xff8bcbb5) : jade;
    final separator = Container(width: 1, height: 24,
        margin: const EdgeInsets.symmetric(horizontal: 10),
        color: night ? Colors.white24 : const Color(0xffe3e5df));
    Widget icon(Tool type, bool active) => Center(child: type == Tool.anchor
        ? Icon(Icons.anchor_rounded, size: 23, color: active ? accent : null)
        : Transform.rotate(angle: .56, child: CustomPaint(
          size: const Size(18, 31),
          painter: _ToolPainter(type, inkColors[brush.pen], highlights[brush.marker], night),
        )));
    Widget tool(Tool type, String name) {
      final active = type == brush.tool;
      return Tooltip(message: name, child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () {
          brush.tool = active && type == Tool.anchor ? Tool.pen : type;
          widget.change();
        },
        child: Container(
          width: 45, height: 44,
          margin: const EdgeInsets.symmetric(horizontal: 2),
          decoration: BoxDecoration(
            color: active ? accent.withValues(alpha: .12) : null,
            borderRadius: BorderRadius.circular(12),
          ),
          child: icon(type, active),
        ),
      ));
    }

    Widget expanded() => FittedBox(fit: BoxFit.scaleDown, child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 7, 12, 7),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            _grip(Tooltip(message: '拖动工具栏', triggerMode: TooltipTriggerMode.manual,
                child: SizedBox(width: 38, height: 44,
                child: Icon(Icons.drag_indicator_rounded, size: 24, color: accent)))),
            tool(Tool.pen, '钢笔'),
            tool(Tool.marker, '荧光笔'),
            tool(Tool.eraser, '橡皮擦'),
            tool(Tool.anchor, '锚点'),
            separator,
            if (brush.tool == Tool.anchor)
              SizedBox(width: 200, child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text('拖中心改锚点，拖两端选词', style: TextStyle(
                    fontSize: 14, fontWeight: FontWeight.w600, color: accent)),
                const Text('拖框移动，点笔画增减选择', style: TextStyle(fontSize: 12)),
              ]))
            else ...[
            for (var i = 0; i < brush.colors.length; i++)
              Semantics(label: (brush.highlighting ? ['黄色','珊瑚色','浅蓝色','浅绿色']
                  : ['墨黑','朱红','蓝色','绿色'])[i], button: true,
                child: InkResponse(onTap: () {
                  if (brush.tool == Tool.eraser) brush.tool = Tool.pen;
                  brush.highlighting ? brush.marker = i : brush.pen = i;
                  widget.change();
                }, child: SizedBox(width: 38, height: 44, child: Center(
                  child: Container(
                    width: 28, height: 28, padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(shape: BoxShape.circle,
                      border: Border.all(width: 1.6, color: brush.index == i && brush.tool != Tool.eraser
                          ? (night && i == 0 ? Colors.white : brush.colors[i]) : Colors.transparent)),
                    child: DecoratedBox(decoration: BoxDecoration(
                        shape: BoxShape.circle, color: brush.colors[i])),
                  ),
                )))),
            PopupMenuButton<int>(
              tooltip: '笔触粗细',
              icon: const Icon(Icons.line_weight_rounded, size: 22),
              onSelected: (i) {
                if (brush.tool == Tool.eraser) brush.tool = Tool.pen;
                brush.highlighting ? brush.markerSize = i : brush.penSize = i;
                widget.change();
              },
              itemBuilder: (_) => [
                for (var i = 0; i < 3; i++)
                  PopupMenuItem(value: i, child: Row(children: [
                    SizedBox(width: 24, child: brush.thickness == i ? Icon(Icons.check, size: 18, color: accent) : null),
                    Text(['细','中','粗'][i]), const SizedBox(width: 14),
                    Container(height: [1.4, 2.8, 5.0][i], width: 50,
                        decoration: BoxDecoration(color: accent, borderRadius: BorderRadius.circular(5))),
                  ])),
              ],
            ),
            ],
            separator,
            IconButton(tooltip: '撤销', icon: const Icon(Icons.undo_rounded), onPressed: widget.undo),
            IconButton(tooltip: '重做', icon: const Icon(Icons.redo_rounded), onPressed: widget.redo),
            IconButton(tooltip: '收起手写工具栏', onPressed: widget.toggleCollapsed,
                icon: Icon(Icons.keyboard_arrow_down_rounded, size: 28, color: accent)),
          ]),
        ));

    final content = widget.collapsed
        ? _grip(Tooltip(message: '展开手写工具栏', triggerMode: TooltipTriggerMode.manual,
            child: SizedBox.square(dimension: 48, child: icon(brush.tool, true))))
        : expanded();
    return CustomSingleChildLayout(
      delegate: _BarLayout(_drag ?? widget.position),
      child: DecoratedBox(key: _bar,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(24),
          boxShadow: const [
            BoxShadow(blurRadius: 23, offset: Offset(0, 5), color: Color(0x160e362a)),
            BoxShadow(blurRadius: 4, offset: Offset(0, 2), color: Color(0x0b0e362a)),
          ],
        ),
        child: Material(
          color: night ? const Color(0xff333c37) : Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24),
              side: const BorderSide(color: Color(0x140d4132))),
          clipBehavior: Clip.antiAlias,
          child: MediaQuery.disableAnimationsOf(context) ? content : AnimatedSize(
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeInOutCubic,
            child: content,
          ),
        ),
    ));
  }
}

class _ToolPainter extends CustomPainter {
  final Tool tool;
  final Color pen, marker;
  final bool night;
  _ToolPainter(this.tool, this.pen, this.marker, this.night);

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()..style = PaintingStyle.stroke..strokeWidth = 1.45
      ..strokeJoin = StrokeJoin.round..color = night ? Colors.white : const Color(0xff303c3a);
    void body(Path path, Color color) {
      canvas.drawPath(path, Paint()..color = color);
      canvas.drawPath(path, line);
    }
    if (tool == Tool.pen) {
      body(Path()..moveTo(4, 17)..lineTo(3.5, 11)..lineTo(9, 1)..lineTo(14.5, 11)
        ..lineTo(14, 17)..close(), const Color(0xffe8eeea));
      canvas.drawLine(const Offset(9, 2), const Offset(9, 11), line);
      canvas.drawCircle(const Offset(9, 11), 1.5, Paint()..color = line.color);
      body(Path()..addRRect(RRect.fromLTRBR(4, 16, 14, 30, const Radius.circular(2))), pen);
      canvas.drawLine(const Offset(5, 20), const Offset(13, 20), Paint()..color = Colors.white70);
    } else if (tool == Tool.marker) {
      body(Path()..moveTo(5, 10)..lineTo(5, 5)..lineTo(13, 1)..lineTo(13, 10)..close(), marker);
      body(Path()..moveTo(5, 9)..lineTo(13, 9)..lineTo(15.5, 15)..lineTo(15.5, 29)
        ..lineTo(2.5, 29)..lineTo(2.5, 15)..close(), const Color(0xfffbf9ec));
      body(Path()..addRect(const Rect.fromLTRB(2.5, 15, 15.5, 26)), marker);
    } else {
      body(Path()..addRRect(RRect.fromLTRBR(2, 3, 16, 28, const Radius.circular(3))),
          const Color(0xfff3b3a5));
      body(Path()..moveTo(2, 14)..lineTo(16, 14)..lineTo(16, 25)
        ..quadraticBezierTo(16, 28, 13, 28)..lineTo(5, 28)..quadraticBezierTo(2, 28, 2, 25)
        ..close(), const Color(0xfff4f3ea));
      canvas.drawLine(const Offset(2, 18), const Offset(16, 18), line);
    }
  }

  @override
  bool shouldRepaint(_ToolPainter old) =>
      tool != old.tool || pen != old.pen || marker != old.marker || night != old.night;
}
