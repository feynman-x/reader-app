import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'ink.dart';
import 'layout.dart';
import 'note_background.dart';
import 'text_selection.dart';

typedef _Group = ({List<Trace> traces, Rect bounds, BookPage page, _Target target});

typedef _Target = ({BookLine line, int glyph, Anchor? end});

class AnchorEditor extends ChangeNotifier {
  BookPage? _page;
  Map<BookPage, List<Trace>> _pages = const {};

  void setPages(Map<BookPage, List<Trace>> pages) => _pages = pages;

  BookPage? _facing(BookPage page) => _pages.length == 2
      ? (_pages.keys.first == page ? _pages.keys.last : _pages.keys.first) : null;

  BookPage _source(BookPage page, Stroke stroke) => stroke.opposite ? _facing(page) ?? page : page;
  BookPage get _anchorPage => _source(_page!, _selected.first.stroke);
  double _x(BookPage page) => _pages.length == 2 && page == _pages.keys.last
      ? page.size.width + BookPage.spreadGap : 0;
  Offset _offset(BookPage page) => Offset(_x(page) - _x(_page!), 0);
  Offset get _anchorOffset => _offset(_anchorPage);

  // Keep the pointer in the note's coordinates when grabbing its facing anchor.
  BookPage inputPage(BookPage page, Offset point) {
    if (!hasSelection || page == _page || page != _anchorPage) return page;
    final range = _range(_target!);
    if ((_connector(_target!, range) - point).distance <= 14 ||
        range.boxes.any((box) => box.inflate(5).contains(point)) ||
        range.grab(point, stylus: true)) {
      return _page!;
    }
    return page;
  }

  final _selected = <Trace>{};
  bool get hasSelection => _selected.isNotEmpty;
  bool isSelected(Trace trace) => _selected.contains(trace);
  _Target? _target, _preview;
  PageSelection? _resize;
  Offset? _start;
  bool _dragging = false;
  bool get isDragging => _dragging || moving.value.isNotEmpty;
  Offset _shift = Offset.zero;
  // Only repaint the original ink when the drag starts or ends.
  final moving = ValueNotifier<Set<Trace>>(const {});

  final mergeTarget = ValueNotifier<Stroke?>(null);
  final _candidates = <_Group>[];
  _Group? _merge;

  static Rect _box(_Target target) => target.line.glyphBox(target.glyph);
  static Rect _boundsOf(Iterable<Trace> traces) =>
      traces.map((t) => t.bounds.inflate(t.stroke.width / 2)).reduce((a, b) => a.expandToInclude(b));
  Rect get _bounds => _selected.map((t) => t.bounds).reduce((a, b) => a.expandToInclude(b));
  Rect get _dragBounds => _bounds.inflate(_selected.map((t) => t.stroke.width).reduce(math.max) * .75);
  Rect get _frame {
    final box = _bounds;
    return box.inflate(5).expandToInclude(Rect.fromCenter(center: box.center, width: 22, height: 22));
  }

  @override
  void dispose() {
    mergeTarget.dispose();
    moving.dispose();
    super.dispose();
  }

  void _endMerge() {
    _candidates.clear();
    _merge = null;
    mergeTarget.value = null;
  }

  void clear() {
    _endMerge();
    moving.value = const {};
    _shift = Offset.zero;
    _page = null;
    _selected.clear();
    _target = _preview = null;
    _resize = null;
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
    final page = _anchorPage;
    if (!(Offset.zero & page.size).contains(point)) return null;
    final line = page.nearestLine(point);
    if (line.paragraph == null || !line.box.contains(point)) return null;
    final glyph = line.nearestGlyph(point.dx);
    if (line.glyphText(glyph).trim().isEmpty) return null;
    return (line: line, glyph: glyph, end: null);
  }

  void _prepareMerge(List<Trace> traces) {
    final key = _selected.first.stroke.groupKey;
    if (_selected.any((t) => t.stroke.groupKey != key) ||
        traces.any((t) => t.stroke.groupKey == key && !_selected.contains(t))) {
      return;
    }
    _collectCandidates(_page!, traces);
    final facing = _facing(_page!);
    if (facing != null) _collectCandidates(facing, _pages[facing]!);
  }

  void _collectCandidates(BookPage page, List<Trace> traces) {
    final key = _selected.first.stroke.groupKey;
    final groups = <(Anchor, int, int?), List<Trace>>{};
    for (final trace in traces) {
      final stroke = trace.stroke;
      if (stroke.marker || stroke.rangeEnd != null) continue;
      if (stroke.groupKey == key) continue;
      (groups[stroke.groupKey] ??= []).add(trace);
    }
    for (final group in groups.values) {
      final anchor = group.first.stroke.anchor;
      final line = _source(page, group.first.stroke).lines.where((l) => l.contains(anchor)).firstOrNull;
      if (line?.paragraph == null) continue;
      final bounds = _boundsOf(group).shift(_offset(page));
      _candidates.add((traces: group, bounds: bounds, page: page,
          target: (line: line!, glyph: anchor.offset, end: group.first.stroke.anchorEnd)));
    }
  }

  static const _mergeDistance = 24.0;

  static T? mergeCandidate<T>(Rect box, Iterable<T> candidates, Rect Function(T) bounds,
      {bool Function(T)? eligible}) {
    var bestDistanceSquared = _mergeDistance * _mergeDistance;
    var bestArea = -1.0;
    T? best;
    for (final group in candidates) {
      final overlap = box.intersect(bounds(group));
      // Negative intersection dimensions are the gaps between the two axes' intervals.
      final dx = math.min(0.0, overlap.width);
      final dy = math.min(0.0, overlap.height);
      final squared = dx * dx + dy * dy;
      final area = overlap.isEmpty ? 0.0 : overlap.width * overlap.height;
      if (squared < bestDistanceSquared || (squared == bestDistanceSquared && area > bestArea)) {
        if (eligible != null && !eligible(group)) continue;
        bestDistanceSquared = squared;
        bestArea = area;
        best = group;
      }
    }
    return best;
  }

  BookPage get _destination {
    final other = _facing(_page!);
    if (other == null) return _page!;
    final center = _bounds.center.dx + _shift.dx - _page!.size.width / 2;
    return (center - _offset(other).dx).abs() < center.abs() ? other : _page!;
  }

  void _previewMerge() {
    final destination = _destination;
    _merge = mergeCandidate(_boundsOf(_selected).shift(_shift), _candidates, (group) => group.bounds,
        eligible: (group) => group.page == destination);
    mergeTarget.value = _merge?.traces.first.stroke;
  }

  PageSelection _range(_Target target) =>
      PageSelection.forNote(_anchorPage, target.line, target.glyph, target.end);

  static Offset _connector(_Target target, PageSelection range) {
    if (target.end == null) return _box(target).bottomCenter;
    final boxes = range.boxes.toList();
    var half = boxes.fold(0.0, (total, rect) => total + rect.width) / 2;
    for (final box in boxes) {
      if (half <= box.width) return Offset(box.left + half, box.bottom);
      half -= box.width;
    }
    return boxes.last.bottomCenter;
  }

  void move(Offset point, [List<Trace> traces = const []]) {
    if (_target == null || _start == null) return;
    final delta = point - _start!;
    if (!_dragging && moving.value.isEmpty) {
      if (delta.distance < 4) return;
      final range = _range(_target!);
      final local = _start! - _anchorOffset;
      final distance = (_connector(_target!, range) - local).distance;
      if (distance > 7 && range.grab(local, stylus: true)) {
        _resize = range;
        _dragging = true;
      } else if (distance > 7 && _frame.contains(_start!)) {
        _prepareMerge(traces);
        moving.value = _selected;
      } else if (distance <= 14 || range.boxes.any((box) => box.inflate(5).contains(local))) {
        _dragging = true;
      } else {
        return;
      }
    }
    if (moving.value.isNotEmpty) {
      // Leave room for round stroke caps, even at maximum pressure.
      final box = _dragBounds;
      final size = _page!.size;
      final left = -_x(_page!);
      final right = left + size.width + (_pages.length == 2 ? size.width + BookPage.spreadGap : 0);
      _shift = Offset(delta.dx.clamp(math.min(0.0, left - box.left), math.max(0.0, right - box.right)),
          delta.dy.clamp(math.min(0.0, -box.top), math.max(0.0, size.height - box.bottom)));
      if (_candidates.isNotEmpty) _previewMerge();
      notifyListeners();
      return;
    }
    final resize = _resize;
    if (resize != null) {
      resize.move(point - _anchorOffset);
      _preview = (line: resize.firstLine, glyph: resize.firstOffset, end: resize.lastAnchor);
      notifyListeners();
      return;
    }
    final preview = _textAt(point - _anchorOffset);
    if (preview == _preview) return;
    _preview = preview;
    notifyListeners();
  }

  static Trace? hitTest(BookPage page, Offset point, List<Trace> traces, {BookPage? facing}) {
    Trace? hit;
    var distance = double.infinity;
    for (final trace in traces.reversed) {
      final stroke = trace.stroke;
      if (stroke.marker || stroke.rangeEnd != null) continue;
      final d = trace.distanceTo(point);
      if (d < distance && d < 7 + stroke.width / 2 &&
          (stroke.opposite ? facing ?? page : page).lines.any((l) => l.paragraph != null && l.contains(stroke.anchor))) {
        hit = trace;
        distance = d;
      }
    }
    return hit;
  }

  void _tap(Offset point, List<Trace> traces) {
    final hit = hitTest(_page!, point, traces, facing: _facing(_page!));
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

  Rect? backgroundFrame(BookPage page, List<Trace> traces) {
    if (page != _page || !hasSelection || _dragging || moving.value.isNotEmpty) return null;
    final key = _selected.first.stroke.groupKey;
    if (_selected.any((t) => t.stroke.groupKey != key) ||
        traces.any((t) => t.stroke.groupKey == key && !t.stroke.marker &&
            t.stroke.rangeEnd == null && !_selected.contains(t))) {
      return null;
    }
    // Reserve room for nearby anchor grips and the magnified glyph.
    final frame = _frame;
    if (_page != _anchorPage) return frame;
    final target = _target!;
    final range = _range(target);
    final glyph = _box(target);
    var occupied = frame;
    for (final grip in [range.startHandle, range.endHandle, _connector(target, range)]) {
      if (frame.inflate(60).contains(grip)) {
        occupied = occupied.expandToInclude(Rect.fromCircle(center: grip, radius: 8));
      }
    }
    if (target.end == null && glyph.overlaps(frame)) {
      final area = glyph.expandToInclude(frame);
      final height = math.max(40.0, math.max(26.0, target.line.unit * 1.25) * 1.2 + 12);
      final above = area.top > height + 12;
      occupied = occupied.expandToInclude(area.translate(0, (above ? -1 : 1) * (height + 12)));
    }
    return occupied;
  }

  NoteBackground? get background => _selected.first.stroke.background;

  List<Stroke> toggleBackground(List<Stroke> strokes, NoteBackground style) {
    final next = background == style ? null : style;
    return _replace(strokes, (t) => Trace(t.stroke.withBackground(next), t.samples));
  }

  void _showTarget() {
    final anchor = _selected.first.stroke.anchor;
    _target = (line: _anchorPage.lines.firstWhere((l) => l.contains(anchor)), glyph: anchor.offset,
        end: _selected.first.stroke.anchorEnd);
    notifyListeners();
  }

  List<Stroke>? finish(Offset point, List<Trace> traces, List<Stroke> strokes, {bool handleTap = true}) {
    if (_start == null) return null;
    move(point, traces);
    final start = _start!;
    _start = null;
    if (moving.value.isNotEmpty) {
      final destination = _destination;
      final offset = _offset(destination);
      final box = _dragBounds;
      // Snap a group straddling the gutter wholly onto the chosen page.
      final dx = (_shift.dx - offset.dx).clamp(math.min(0.0, -box.left),
          math.max(0.0, destination.size.width - box.right));
      final delta = Offset(dx.toDouble(), _shift.dy);
      final merge = _merge;
      _endMerge();
      moving.value = const {};
      _shift = Offset.zero;
      if (delta == Offset.zero && destination == _page) {
        notifyListeners();
        return null;
      }
      final crossed = destination != _page;
      final origin = _page!;
      _page = destination;
      if (merge != null) {
        final style = merge.traces.first.stroke.background ?? background;
        final source = _selected.toSet();
        _selected.addAll(merge.traces);
        final box = _boundsOf(source).shift(delta).expandToInclude(merge.bounds.shift(-offset));
        final margin = box.right <= _page!.margin ? -1 : box.left >= _page!.rightEdge ? 1 : 0;
        final id = merge.traces.first.stroke.group ?? DateTime.now().microsecondsSinceEpoch;
        _target = merge.target;
        return _replace(strokes, (trace) {
          final moved = source.contains(trace) ? Trace(trace.stroke, [
            for (final s in trace.samples) (point: s.point + delta, pressure: s.pressure),
          ]) : trace;
          final target = merge.traces.first.stroke;
          return Trace(moved.reanchor(_source(destination, target), merge.target.line, merge.target.glyph, margin, id,
              anchorEnd: merge.target.end, opposite: target.opposite).withBackground(style),
              moved.samples);
        });
      }
      final moved = _bounds.shift(delta);
      final margin = moved.right <= destination.margin ? -1 : moved.left >= destination.rightEdge ? 1 : 0;
      final split = <(Anchor, int, int?), int>{};
      if (crossed) {
        final keys = _selected.map((t) => t.stroke.groupKey).toSet();
        for (final trace in traces) {
          final key = trace.stroke.groupKey;
          if (keys.contains(key) && !_selected.contains(trace)) {
            split.putIfAbsent(key, () => DateTime.now().microsecondsSinceEpoch + split.length);
          }
        }
      }
      return _replace(strokes, (trace) => trace.moved(_source(origin, trace.stroke), delta, margin,
          opposite: crossed ? !trace.stroke.opposite : trace.stroke.opposite, group: split[trace.stroke.groupKey]));
    }
    if (!_dragging) {
      if (handleTap && (point - start).distance < 7) _tap(start, traces);
      return null;
    }
    final target = _preview;
    _resize = null;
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
    final style = background;
    return _replace(strokes, (t) => Trace(
        t.reanchor(_anchorPage, target.line, target.glyph, margin, group,
            anchorEnd: target.end, opposite: _selected.first.stroke.opposite).withBackground(style), t.samples));
  }

  List<Stroke> _replace(List<Stroke> strokes, Trace Function(Trace) change) {
    final updated = {for (final trace in _selected) trace.stroke: change(trace)};
    _selected..clear()..addAll(updated.values);
    notifyListeners();
    return [for (final stroke in strokes) updated[stroke]?.stroke ?? stroke];
  }

  // Follow a selection across reflow only while all its strokes are still together.
  void sync(Map<BookPage, List<Trace>> pages) {
    setPages(pages);
    if (_start != null || _selected.isEmpty) return clear();
    final strokes = _selected.map((t) => t.stroke).toList();
    final anchor = strokes.first.anchor;
    for (final entry in pages.entries) {
      final line = _source(entry.key, strokes.first).lines.where((l) => l.contains(anchor)).firstOrNull;
      if (line == null) continue;
      final traces = {for (final trace in entry.value) trace.stroke: trace};
      if (!strokes.every(traces.containsKey)) continue;
      _page = entry.key;
      _target = (line: line, glyph: anchor.offset, end: strokes.first.anchorEnd);
      _selected..clear()..addAll(strokes.map((s) => traces[s]!));
      notifyListeners();
      return;
    }
    clear();
  }
}

class AnchorHint extends StatefulWidget {
  final AnchorEditor editor;
  final BookPage page;
  final VoidCallback onEnd;
  const AnchorHint(this.editor, this.page, {super.key, required this.onEnd});

  @override
  State<AnchorHint> createState() => _AnchorHintState();
}

class _AnchorHintState extends State<AnchorHint> with SingleTickerProviderStateMixin {
  // Keep the static hint readable for the full duration with reduced motion.
  late final _progress = AnimationController(vsync: this,
      duration: const Duration(milliseconds: 2400), animationBehavior: AnimationBehavior.preserve);

  @override
  void initState() {
    super.initState();
    _progress.forward().then((_) {
      if (mounted) widget.onEnd();
    });
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return IgnorePointer(child: AnimatedBuilder(
      animation: reduceMotion ? kAlwaysCompleteAnimation : _progress,
      builder: (context, _) {
        final t = _progress.value;
        final fade = const Interval(.82, 1, curve: Curves.easeInOut).transform(t);
        return Opacity(opacity: reduceMotion ? 1 : 1 - fade, child: CustomPaint(
          painter: AnchorPainter(widget.editor, widget.page, accent,
              reveal: reduceMotion ? 1 : const Interval(0, .58).transform(t)),
        ));
      },
    ));
  }
}

void paintAnchorMark(Canvas canvas, PageSelection range, Color color) {
  final paint = Paint()..color = color;
  for (final rect in range.boxes) {
    final w = rect.width;
    final h = rect.height;
    final lift = math.min(h * .38, w * .35);
    final path = Path()
      ..moveTo(0, -lift)
      ..cubicTo(0, 0, w * .22, -h * .06, w * .46, -h * .07)
      ..cubicTo(w * .81, -h * .09, w * .94, -h * .12, w, -lift)
      ..cubicTo(w * .96, -h * .06, w * .8, h * .035, w * .47, h * .065)
      ..cubicTo(w * .17, h * .09, -h * .08, 0, 0, -lift)
      ..close();
    // A fine trailing bristle separates from the broad stroke.
    path.moveTo(w * .07, -h * .045);
    path.quadraticBezierTo(w * .2, h * .15, w * .66, h * .06);
    path.quadraticBezierTo(w * .2, h * .19, w * .07, -h * .045);
    canvas.drawPath(path.shift(rect.bottomLeft), paint);
  }
}

// Start at the note so the hint can reveal the curve towards the text.
void paintNoteLink(Canvas canvas, BookPage page, PageSelection range, Rect note, Color color,
    {double progress = 1, bool active = false, Rect? spread}) {
  final rows = range.boxes.toList();
  final row = rows.reduce((a, b) =>
      (a.center - note.center).distanceSquared <= (b.center - note.center).distanceSquared ? a : b);
  final safe = (spread ?? (Offset.zero & page.size)).deflate(6);
  double x(double value) => value.clamp(safe.left, safe.right);
  double y(double value) => value.clamp(safe.top, safe.bottom);
  final close = row.inflate(16).overlaps(note);
  final beside = note.left >= row.right || note.right <= row.left;
  var side = note.center.dx < row.center.dx ? -1.0 : 1.0;
  if (close && !beside) {
    // Prefer the shorter hook unless it would run out of room at a page edge.
    final left = math.min(note.left, row.left) - safe.left;
    final right = safe.right - math.max(note.right, row.right);
    if (math.min(left, right) < 16) {
      side = left > right ? -1 : 1;
    } else {
      side = (note.left - row.left).abs() < (note.right - row.right).abs() ? -1 : 1;
    }
  }
  final end = Offset(x(row.center.dx + side * row.width * .36), y(row.bottom - row.height * .055));
  final gutter = x(side < 0 ? page.margin - 5 : page.rightEdge + 5);
  final atEdge = note.bottom < row.top && (gutter - note.center.dx).abs() < row.height * 2;
  final path = Path();
  final Offset dot;
  if (close) {
    final edge = (beside ? -side : side) < 0 ? note.left : note.right;
    // Separate the two ends vertically so the hook cannot fold back on itself.
    final above = note.center.dy < end.dy;
    final targetY = end.dy + (above ? -11 : 11);
    dot = Offset(x(edge), y(targetY.clamp(note.top, note.bottom)));
    path.moveTo(dot.dx, dot.dy);
    if (beside) {
      final bow = y(end.dy + (safe.bottom - end.dy < 14 ? -14 : 14));
      path.cubicTo(dot.dx, bow, end.dx, bow, end.dx, end.dy);
    } else {
      final outer = x((side < 0 ? math.min(dot.dx, row.left) : math.max(dot.dx, row.right)) + side * 16);
      path.cubicTo(outer, dot.dy, outer, end.dy, end.dx, end.dy);
    }
  } else {
    dot = Offset(x((atEdge ? gutter : end.dx).clamp(note.left, note.right)),
        y(end.dy.clamp(note.top, note.bottom)));
    path.moveTo(dot.dx, dot.dy);
    if (atEdge) {
      // Turn in the margin, keeping the final segment in the line gap.
      final turn = math.min(row.height * .55, (end.dx - gutter).abs() / 2);
      path.cubicTo(gutter, dot.dy, gutter, y(end.dy - turn * 2), gutter, y(end.dy - turn));
      path.quadraticBezierTo(gutter, end.dy, x(gutter - side * turn), end.dy);
      path.quadraticBezierTo((gutter + end.dx) / 2, y(end.dy + 3), end.dx, end.dy);
    } else {
      final bend = math.max(10.0, (dot.dx - end.dx).abs() * .42);
      path.cubicTo(dot.dx, dot.dy + (end.dy - dot.dy) * .92,
          x(end.dx + side * bend), y(end.dy + 2), end.dx, end.dy);
    }
  }
  final pen = Paint()..color = color;
  canvas.drawCircle(dot, active ? 3.4 : 2.8, pen);
  pen..style = PaintingStyle.stroke..strokeWidth = active ? 1.6 : 1.15;
  if (progress < 1) {
    final metric = path.computeMetrics().first;
    final length = metric.length * progress;
    canvas.drawPath(metric.extractPath(0, length), pen);
    final tip = metric.getTangentForOffset(length)?.position ?? dot;
    canvas.drawCircle(tip, 4.5, pen..style = PaintingStyle.fill);
  } else {
    canvas.drawPath(path, pen);
  }
}

class AnchorPainter extends CustomPainter {
  final AnchorEditor editor;
  final BookPage page;
  final Color accent;
  final double? reveal;
  final double fusion;
  final Color? paper;
  AnchorPainter(this.editor, this.page, this.accent, {this.reveal, this.fusion = 0, this.paper}) : super(repaint: editor);

  @override
  void paint(Canvas canvas, Size size) {
    if (editor._page != page || editor._selected.isEmpty) return;
    final merge = editor._merge;
    final source = merge == null ? editor._anchorPage : editor._source(merge.page, merge.traces.first.stroke);
    final x = editor._x(source);
    canvas.save();
    canvas.translate(x, 0);
    _paint(canvas, source, (Offset.zero & size).translate(-x, 0), merge);
    canvas.restore();
  }

  void _paint(Canvas canvas, BookPage source, Rect spread, _Group? merge) {
    final size = source.size;
    final offset = -editor._offset(source);
    final target = merge?.target ?? editor._preview ?? editor._target!;
    final glyph = AnchorEditor._box(target);
    final range = PageSelection.forNote(source, target.line, target.glyph, target.end);
    final handle = AnchorEditor._connector(target, range);
    var box = editor._frame.shift(editor._shift + offset);
    final pen = Paint()..color = accent..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round..strokeJoin = StrokeJoin.round;
    if (reveal == null) {
      canvas.save();
      canvas.translate(editor._shift.dx + offset.dx, editor._shift.dy);
      if (editor.moving.value.isNotEmpty && editor.background != null && paper != null) {
        paintNoteBackground(canvas, AnchorEditor._boundsOf(editor._selected).inflate(6),
            editor.background!, paper!, accent);
      }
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
    if (merge != null) {
      final other = merge.bounds.shift(offset).inflate(5);
      final combined = box.expandToInclude(other);
      box = Rect.lerp(box, combined, fusion)!;
      final incoming = Rect.lerp(other, combined, fusion)!;
      final radius = Radius.circular(5 + 8 * math.sin(math.pi * fusion));
      final shape = Path.combine(PathOperation.union,
          Path()..addRRect(RRect.fromRectAndRadius(box, radius)),
          Path()..addRRect(RRect.fromRectAndRadius(incoming, radius)));
      canvas.drawPath(shape, Paint()..color = accent.withValues(alpha: .12 + .1 * (1 - fusion)));
      canvas.drawPath(shape, pen..strokeWidth = 2);
    }
    final frame = RRect.fromRectAndRadius(box, const Radius.circular(5));
    final t = reveal ?? 1.0;
    final outline = const Interval(0, .28, curve: Curves.easeInOut).transform(t);
    if (outline < 1) {
      final contour = (Path()..addRRect(frame)).computeMetrics().first;
      canvas.drawPath(contour.extractPath(0, contour.length * outline), pen..strokeWidth = 1.8);
      return;
    }
    if (merge == null) canvas.drawRRect(frame, pen..strokeWidth = reveal == null ? 1.2 : 1.8);
    final near = Offset(handle.dx.clamp(frame.left, frame.right), handle.dy.clamp(frame.top, frame.bottom));
    final gap = (near - handle).distance;
    final link = const Interval(.28, .66, curve: Curves.easeInOut).transform(t);
    final note = reveal == null ? box : AnchorEditor._boundsOf(editor._selected).shift(offset).inflate(5);
    paintNoteLink(canvas, source, range, note, accent, progress: link, active: true, spread: spread);
    if (link < 1) return;
    final pulse = Curves.easeOut.transform(const Interval(.66, 1).transform(t));
    if (pulse < 1) {
      canvas.drawCircle(handle, 8 + 15 * pulse, Paint()
        ..style = PaintingStyle.stroke..strokeWidth = 2
        ..color = accent.withValues(alpha: .6 * (1 - pulse)));
    }
    paintAnchorMark(canvas, range, accent);
    if (reveal == null && merge == null && editor.moving.value.isEmpty) {
      for (final grip in [range.startHandle, range.endHandle]) {
        canvas.drawCircle(grip, 6, Paint()..color = Colors.white);
        canvas.drawCircle(grip, 4.5, Paint()..color = accent);
      }
    }
    canvas.drawCircle(handle, 6.5 + 2 * (1 - pulse), Paint()..color = accent);
    canvas.drawCircle(handle, 3, Paint()..color = Colors.white);
    // A short connector can disappear between the handwriting and the glyph.
    final magnify = glyph.overlaps(box) || (reveal != null && gap < 28);
    if (merge != null || editor._resize != null || target.end != null) return;
    if (editor._dragging ? editor._preview == null : !magnify) return;

    final text = target.line.glyphText(target.glyph);
    final font = reveal == null ? 23.0 : math.max(26.0, target.line.unit * 1.25);
    final label = TextPainter(
      text: TextSpan(text: text.trim().isEmpty ? '空格' : text, style: TextStyle(
        fontFamily: target.line.fontFamily, fontSize: font, height: 1.2,
        color: accent.computeLuminance() > .45 ? Colors.black : Colors.white)),
      textDirection: TextDirection.ltr,
    )..layout();
    final height = math.max(40.0, label.height + 12);
    final width = math.max(height, label.width + 16);
    final area = editor._dragging ? glyph : glyph.expandToInclude(frame.outerRect);
    final distance = height / 2 + 12;
    final center = Offset(glyph.center.dx.clamp(width / 2, math.max(width / 2, size.width - width / 2)),
        area.top > height + 12 ? area.top - distance : math.min(area.bottom + distance, size.height - height / 2));
    final badge = RRect.fromRectAndRadius(Rect.fromCenter(center: center, width: width, height: height),
        const Radius.circular(10));
    canvas.drawRRect(badge, Paint()..color = accent);
    label.paint(canvas, center - label.size.center(Offset.zero));
    label.dispose();
  }

  @override
  bool shouldRepaint(AnchorPainter oldDelegate) =>
      oldDelegate.page != page || oldDelegate.editor != editor || oldDelegate.accent != accent ||
      oldDelegate.reveal != reveal || oldDelegate.fusion != fusion || oldDelegate.paper != paper;
}
