import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'ink.dart';
import 'layout.dart';

typedef _Target = ({BookLine line, int glyph});

class AnchorEditor extends ChangeNotifier {
  BookPage? _page;
  final _selected = <Trace>{};
  _Target? _target, _preview;
  Offset? _start;
  bool _dragging = false;
  Offset _shift = Offset.zero;
  // Only repaint the original ink when the drag starts or ends.
  final moving = ValueNotifier<Set<Trace>>(const {});

  static Rect _box(_Target target) => target.line.glyphBox(target.glyph);
  Rect get _bounds => _selected.map((t) => t.bounds).reduce((a, b) => a.expandToInclude(b));
  Rect get _frame {
    final box = _bounds;
    return box.inflate(5).expandToInclude(Rect.fromCenter(center: box.center, width: 22, height: 22));
  }

  @override
  void dispose() {
    moving.dispose();
    super.dispose();
  }

  void clear() {
    moving.value = const {};
    _shift = Offset.zero;
    _page = null;
    _selected.clear();
    _target = _preview = null;
    _start = null;
    _dragging = false;
    notifyListeners();
  }

  void start(BookPage page, Offset point) {
    if (_page != page) clear();
    _page = page;
    _start = point;
  }

  _Target? _textAt(Offset point) {
    final page = _page!;
    if (!(Offset.zero & page.size).contains(point)) return null;
    final line = page.nearestLine(point);
    if (line.paragraph == null || !line.box.contains(point)) return null;
    final glyph = line.nearestGlyph(point.dx);
    if (line.glyphText(glyph).trim().isEmpty) return null;
    return (line: line, glyph: glyph);
  }

  void move(Offset point) {
    if (_target == null || _start == null) return;
    final delta = point - _start!;
    if (!_dragging && moving.value.isEmpty) {
      if (delta.distance < 4) return;
      final glyph = _box(_target!);
      final distance = (glyph.bottomCenter - _start!).distance;
      if (distance > 7 && _frame.contains(_start!)) {
        moving.value = _selected;
      } else if (distance <= 14 || glyph.inflate(5).contains(_start!)) {
        _dragging = true;
      } else {
        return;
      }
    }
    if (moving.value.isNotEmpty) {
      // Leave room for round stroke caps, even at maximum pressure.
      final box = _bounds.inflate(_selected.map((t) => t.stroke.width).reduce(math.max) * .75);
      final size = _page!.size;
      _shift = Offset(delta.dx.clamp(math.min(0.0, -box.left), math.max(0.0, size.width - box.right)),
          delta.dy.clamp(math.min(0.0, -box.top), math.max(0.0, size.height - box.bottom)));
      notifyListeners();
      return;
    }
    final preview = _textAt(point);
    if (preview == _preview) return;
    _preview = preview;
    notifyListeners();
  }

  void _tap(Offset point, List<Trace> traces) {
    Trace? hit;
    var distance = double.infinity;
    for (final trace in traces.reversed) {
      final stroke = trace.stroke;
      if (stroke.marker || stroke.rangeEnd != null) continue;
      final d = trace.distanceTo(point);
      if (d < distance && d < 7 + stroke.width / 2 &&
          _page!.lines.any((l) => l.paragraph != null && l.contains(stroke.anchor))) {
        hit = trace;
        distance = d;
      }
    }
    if (hit == null) return clear();
    if (_selected.isEmpty) return selectGroup(_page!, traces, hit.stroke);
    if (!_selected.remove(hit)) _selected.add(hit);
    if (_selected.isEmpty) return clear();
    _showTarget();
  }

  void selectGroup(BookPage page, List<Trace> traces, Stroke stroke) {
    _page = page;
    _selected..clear()..addAll(traces.where((t) => !t.stroke.marker &&
        t.stroke.rangeEnd == null && t.stroke.groupKey == stroke.groupKey));
    if (_selected.isEmpty) return clear();
    _showTarget();
  }

  void _showTarget() {
    final anchor = _selected.first.stroke.anchor;
    _target = (line: _page!.lines.firstWhere((l) => l.contains(anchor)), glyph: anchor.offset);
    notifyListeners();
  }

  List<Stroke>? finish(Offset point, List<Trace> traces, List<Stroke> strokes) {
    if (_start == null) return null;
    move(point);
    final start = _start!;
    _start = null;
    if (moving.value.isNotEmpty) {
      final delta = _shift;
      moving.value = const {};
      _shift = Offset.zero;
      if (delta == Offset.zero) {
        notifyListeners();
        return null;
      }
      final box = _bounds.shift(delta);
      final margin = box.right <= _page!.margin ? -1 : box.left >= _page!.rightEdge ? 1 : 0;
      return _replace(strokes, (trace) => trace.moved(_page!, delta, margin));
    }
    if (!_dragging) {
      if ((point - start).distance < 7) _tap(start, traces);
      return null;
    }
    final target = _preview;
    _dragging = false;
    _preview = null;
    if (target == null || (target == _target && _selected.every(
        (t) => t.stroke.groupKey == _selected.first.stroke.groupKey))) {
      notifyListeners();
      return null;
    }

    final group = DateTime.now().microsecondsSinceEpoch;
    final side = _selected.first.stroke.margin;
    final margin = _selected.every((t) => t.stroke.margin == side) ? side : 0;
    _target = target;
    return _replace(strokes, (t) => Trace(
        t.reanchor(_page!, target.line, target.glyph, margin, group), t.samples));
  }

  List<Stroke> _replace(List<Stroke> strokes, Trace Function(Trace) change) {
    final updated = {for (final trace in _selected) trace.stroke: change(trace)};
    _selected..clear()..addAll(updated.values);
    notifyListeners();
    return [for (final stroke in strokes) updated[stroke]?.stroke ?? stroke];
  }

  // Follow a selection across reflow only while all its strokes are still together.
  void sync(Map<BookPage, List<Trace>> pages) {
    if (_start != null || _selected.isEmpty) return clear();
    final strokes = _selected.map((t) => t.stroke).toList();
    final anchor = strokes.first.anchor;
    for (final entry in pages.entries) {
      final line = entry.key.lines.where((l) => l.contains(anchor)).firstOrNull;
      if (line == null) continue;
      final traces = {for (final trace in entry.value) trace.stroke: trace};
      if (!strokes.every(traces.containsKey)) break;
      _page = entry.key;
      _target = (line: line, glyph: anchor.offset);
      _selected..clear()..addAll(strokes.map((s) => traces[s]!));
      notifyListeners();
      return;
    }
    clear();
  }
}

class AnchorHint extends StatelessWidget {
  final AnchorEditor editor;
  final BookPage page;
  final VoidCallback onEnd;
  const AnchorHint(this.editor, this.page, {super.key, required this.onEnd});

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return IgnorePointer(child: TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1), duration: const Duration(milliseconds: 1500),
      onEnd: onEnd,
      builder: (context, t, _) {
        final opacity = math.min(1.0, math.min(t / .12, (1 - t) / .28));
        return Opacity(opacity: reduceMotion ? 1 : opacity, child: CustomPaint(
          painter: AnchorPainter(editor, page, accent,
              reveal: reduceMotion ? 1 : Curves.easeOut.transform((t / .35).clamp(0.0, 1.0))),
        ));
      },
    ));
  }
}

class AnchorPainter extends CustomPainter {
  final AnchorEditor editor;
  final BookPage page;
  final Color accent;
  final double? reveal;
  AnchorPainter(this.editor, this.page, this.accent, {this.reveal}) : super(repaint: editor);

  @override
  void paint(Canvas canvas, Size size) {
    if (editor._page != page || editor._selected.isEmpty) return;
    final target = editor._preview ?? editor._target!;
    final glyph = AnchorEditor._box(target);
    final handle = glyph.bottomCenter;
    final box = editor._frame.shift(editor._shift);
    final pen = Paint()..color = accent..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round..strokeJoin = StrokeJoin.round;
    if (reveal == null) {
      canvas.save();
      canvas.translate(editor._shift.dx, editor._shift.dy);
      for (final trace in editor._selected) {
        final path = Path();
        final first = trace.samples.first.point;
        path.moveTo(first.dx, first.dy);
        for (final s in trace.samples) {
          path.lineTo(s.point.dx, s.point.dy);
        }
        canvas.drawPath(path, pen..strokeWidth = trace.stroke.width + 1);
      }
      canvas.restore();
    }
    final frame = RRect.fromRectAndRadius(box, const Radius.circular(5));
    canvas.drawRRect(frame, pen..strokeWidth = 1.2);
    var near = Offset(handle.dx.clamp(frame.left, frame.right), handle.dy.clamp(frame.top, frame.bottom));
    if (reveal != null && (near - handle).distance < 8) near = frame.outerRect.centerRight;
    final tip = Offset.lerp(near, handle, reveal ?? 1)!;
    canvas.drawLine(near, tip, pen..strokeWidth = 1.5);
    if (reveal != null && reveal! < 1) {
      canvas.drawCircle(tip, 3.5, Paint()..color = accent);
      return;
    }
    final highlight = RRect.fromRectAndRadius(glyph, const Radius.circular(4));
    canvas.drawRRect(highlight, Paint()..color = accent.withValues(alpha: .18));
    canvas.drawRRect(highlight, pen);
    canvas.drawCircle(handle, 6.5, Paint()..color = accent);
    canvas.drawCircle(handle, 3, Paint()..color = Colors.white);
    // Also reveal the current character when the handwriting covers its anchor.
    if (editor._dragging ? editor._preview == null : !glyph.overlaps(frame.outerRect)) return;

    final text = target.line.glyphText(target.glyph);
    final label = TextPainter(
      text: TextSpan(text: text.trim().isEmpty ? '空格' : text, style: TextStyle(
        fontFamily: 'NotoSerifSC', fontSize: 23, height: 1.2,
        color: accent.computeLuminance() > .45 ? Colors.black : Colors.white)),
      textDirection: TextDirection.ltr,
    )..layout();
    final width = math.max(40.0, label.width + 16);
    final area = editor._dragging ? glyph : glyph.expandToInclude(frame.outerRect);
    final center = Offset(glyph.center.dx.clamp(width / 2, math.max(width / 2, size.width - width / 2)),
        area.top > 52 ? area.top - 32 : math.min(area.bottom + 32, size.height - 20));
    final badge = RRect.fromRectAndRadius(Rect.fromCenter(center: center, width: width, height: 40),
        const Radius.circular(10));
    canvas.drawRRect(badge, Paint()..color = accent);
    label.paint(canvas, center - label.size.center(Offset.zero));
    label.dispose();
  }

  @override
  bool shouldRepaint(AnchorPainter oldDelegate) =>
      oldDelegate.page != page || oldDelegate.editor != editor || oldDelegate.accent != accent ||
      oldDelegate.reveal != reveal;
}
