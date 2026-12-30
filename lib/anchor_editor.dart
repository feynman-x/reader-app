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

  static Rect _box(_Target target) => target.line.glyphBox(target.glyph);

  void clear() {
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
    if (!_dragging) {
      final box = _box(_target!);
      if (!box.inflate(5).contains(_start!) && (box.bottomCenter - _start!).distance > 14) return;
      if ((point - _start!).distance < 4) return;
      _dragging = true;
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
    if (_selected.isEmpty) {
      final key = hit.stroke.groupKey;
      _selected.addAll(traces.where((t) => !t.stroke.marker &&
          t.stroke.rangeEnd == null && t.stroke.groupKey == key));
    } else if (!_selected.remove(hit)) {
      _selected.add(hit);
    }
    if (_selected.isEmpty) return clear();
    final anchor = _selected.first.stroke.anchor;
    _target = (line: _page!.lines.firstWhere((l) => l.contains(anchor)), glyph: anchor.offset);
    notifyListeners();
  }

  List<Stroke>? finish(Offset point, List<Trace> traces, List<Stroke> strokes) {
    if (_start == null) return null;
    move(point);
    final start = _start!;
    _start = null;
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
    final changes = {
      for (final trace in _selected)
        trace.stroke: trace.reanchor(_page!, target.line, target.glyph, margin, group),
    };
    _target = target;
    final updated = [for (final t in _selected) Trace(changes[t.stroke]!, t.samples)];
    _selected..clear()..addAll(updated);
    notifyListeners();
    return [for (final stroke in strokes) changes[stroke] ?? stroke];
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

class AnchorPainter extends CustomPainter {
  final AnchorEditor editor;
  final BookPage page;
  final Color accent;
  AnchorPainter(this.editor, this.page, this.accent) : super(repaint: editor);

  @override
  void paint(Canvas canvas, Size size) {
    if (editor._page != page || editor._selected.isEmpty) return;
    final target = editor._preview ?? editor._target!;
    final glyph = AnchorEditor._box(target);
    final handle = glyph.bottomCenter;
    final box = editor._selected.map((t) => t.bounds).reduce((a, b) => a.expandToInclude(b));
    final pen = Paint()..color = accent..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round..strokeJoin = StrokeJoin.round;
    for (final trace in editor._selected) {
      final path = Path();
      final first = trace.samples.first.point;
      path.moveTo(first.dx, first.dy);
      for (final s in trace.samples) {
        path.lineTo(s.point.dx, s.point.dy);
      }
      canvas.drawPath(path, pen..strokeWidth = trace.stroke.width + 1);
    }
    final frame = RRect.fromRectAndRadius(box.inflate(5), const Radius.circular(5));
    canvas.drawRRect(frame, pen..strokeWidth = 1.2);
    final near = Offset(handle.dx.clamp(frame.left, frame.right), handle.dy.clamp(frame.top, frame.bottom));
    canvas.drawLine(near, handle, pen..strokeWidth = 1.5);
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
      oldDelegate.page != page || oldDelegate.editor != editor || oldDelegate.accent != accent;
}
