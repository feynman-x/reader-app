import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui';

import 'layout.dart';

enum Tool { pen, marker, eraser, anchor }

enum NoteBackground { paper, yellow, floating, sketch }

typedef Sample = ({Offset point, double pressure});

Rect boundsOf(List<Sample> points) {
  var box = Rect.fromPoints(points.first.point, points.first.point);
  for (final s in points) {
    box = box.expandToInclude(Rect.fromPoints(s.point, s.point));
  }
  return box;
}

class Stroke {
  final Anchor anchor;
  // Last glyph of a handwriting anchor. Unlike rangeEnd, this never stretches the ink.
  final Anchor? anchorEnd;
  final int? rangeEnd;
  final int margin;
  final int? group;
  final NoteBackground? background;
  // Coordinates stay local to a page, even when shown opposite the anchor.
  final bool opposite;
  (Anchor, int, int?) get groupKey => (anchor, margin, group);
  final Color color;
  final double width;
  final bool marker, textHighlight;
  final List<Sample> points;

  Stroke(this.anchor, this.rangeEnd, this.color, this.width, this.marker, this.points,
      {this.margin = 0, this.group, this.textHighlight = false, this.anchorEnd, this.background, this.opposite = false});

  Stroke withBackground(NoteBackground? value) => background == value ? this :
      Stroke(anchor, rangeEnd, color, width, marker, points, margin: margin, group: group,
          textHighlight: textHighlight, anchorEnd: anchorEnd, background: value, opposite: opposite);

  static Offset _origin(BookPage page, Rect glyph, int margin, bool range) {
    if (margin < 0) return Offset(page.margin, glyph.center.dy);
    if (margin > 0) return Offset(page.rightEdge, glyph.center.dy);
    return range ? glyph.centerLeft : glyph.center;
  }

  factory Stroke.capture(BookPage page, List<Sample> samples, Color color,
      double width, bool marker, List<Trace> existing, {int? noteId, BookPage? facing}) {
    final box = boundsOf(samples);
    var line = page.nearestLine(box.center);
    final margin = box.left >= page.rightEdge ? 1 : box.right <= page.margin ? -1 : 0;
    final isLine = box.height < line.unit * .78 && box.width > line.unit * 1.6;
    final isLoop = box.width > line.unit * 1.7 && box.height < line.box.height * 1.35 &&
        (samples.first.point - samples.last.point).distance < line.unit;
    final isRange = margin == 0 && line.paragraph != null && (isLine || isLoop) &&
        line.box.overlaps(box.inflate(1)) && box.left >= line.box.left - line.unit &&
        box.right <= line.box.right + line.unit;
    int? end;
    int? group;
    NoteBackground? background;
    var glyph = line.nearestGlyph(isRange ? box.left : box.center.dx);
    if (isRange) {
      final last = line.nearestGlyph(box.right);
      if (last > glyph) end = last + 1;
    } else {
      final handwriting = !marker && line.paragraph != null;
      if (handwriting) {
        if (noteId != null) {
          final previous = existing.lastOrNull?.stroke;
          if (previous != null && previous.group == noteId) {
            final source = previous.opposite ? facing ?? page : page;
            final row = source.lines.firstWhere((l) => l.contains(previous.anchor));
            return Stroke._relative(source, row, previous.anchor.offset, samples, color,
                width, false, previous.margin == margin ? margin : 0, null, noteId,
                anchorEnd: previous.anchorEnd, background: previous.background, opposite: previous.opposite);
          }
          final start = samples.first.point;
          final row = page.nearestLine(start);
          if (row.paragraph != null) line = row;
          return Stroke._relative(page, line, line.nearestTextGlyph(start.dx), samples,
              color, width, false, margin, null, noteId);
        }
        group = DateTime.now().microsecondsSinceEpoch;
        // Avoid anchoring a left margin note to the paragraph indent.
        final first = line.text.indexOf(RegExp(r'\S'), line.start);
        if (first > glyph && first < line.end) glyph = first;
      }
      for (final trace in existing.reversed) {
        if (trace.stroke.rangeEnd != null || trace.stroke.marker != marker ||
            trace.stroke.margin != margin) {
          continue;
        }
        if (trace.bounds.inflate(12).overlaps(box.inflate(.5))) {
          final previous = trace.stroke.anchor;
          final match = page.lines.where((l) => l.contains(previous)).firstOrNull;
          if (match != null && match.block == line.block) {
            // Do not chain adjacent characters into one long handwritten note.
            if (handwriting) {
              final combined = existing.where((t) => t.stroke.groupKey == trace.stroke.groupKey &&
                  t.stroke.rangeEnd == null && !t.stroke.marker)
                  .fold(box, (rect, t) => rect.expandToInclude(t.bounds));
              if (combined.longestSide > line.unit * 1.65) break;
              group = trace.stroke.group;
              background = trace.stroke.background;
            }
            line = match;
            glyph = previous.offset;
            break;
          }
        }
      }
    }
    return Stroke._relative(page, line, glyph, samples, color, width, marker, margin, end, group, background: background);
  }

  factory Stroke._relative(BookPage page, BookLine line, int glyph, List<Sample> samples,
      Color color, double width, bool marker, int margin, int? end, int? group,
      {Anchor? anchorEnd, NoteBackground? background, bool opposite = false}) {
    final firstBox = line.glyphBox(glyph);
    final origin = _origin(page, firstBox, margin, end != null);
    final span = end == null ? line.unit : line.glyphBox(end - 1).right - origin.dx;
    return Stroke((block: line.block, offset: glyph), end, color, width, marker, [
      for (final s in samples)
        (point: Offset((s.point.dx - origin.dx) / math.max(span, .01),
            (s.point.dy - origin.dy) / line.unit), pressure: s.pressure),
    ], margin: margin, group: group, anchorEnd: anchorEnd, background: background, opposite: opposite);
  }

  // A range is intersected with each new line, even across page breaks.
  // Freehand notes keep their geometry in font units, images in image units.
  Iterable<Trace> project(BookPage page) sync* {
    for (final line in page.lines) {
      if (line.block != anchor.block || line.end <= anchor.offset ||
          line.start >= (rangeEnd ?? anchor.offset + 1)) {
        continue;
      }
      final first = line.glyphBox(math.max(anchor.offset, line.start));
      final origin = _origin(page, first, margin, rangeEnd != null);
      final span = rangeEnd == null ? line.unit :
          line.glyphBox(math.min(rangeEnd!, line.end) - 1).right - origin.dx;
      yield Trace(this, [
        for (final s in points)
          (point: origin.translate(s.point.dx * span, s.point.dy * line.unit), pressure: s.pressure),
      ], highlightHeight: textHighlight ? line.unit * 1.18 : null);
    }
  }

  Map<String, dynamic> toJson() => {
    'block': anchor.block, 'offset': anchor.offset, 'end': rangeEnd,
    if (anchorEnd case final last?) 'anchorEnd': {'block': last.block, 'offset': last.offset},
    'margin': margin,
    if (textHighlight) 'textHighlight': true,
    if (group != null) 'group': group,
    if (opposite) 'opposite': true,
    if (background != null) 'background': background!.name,
    'color': color.toARGB32(), 'width': width, 'marker': marker,
    'points': [for (final s in points) [s.point.dx, s.point.dy, s.pressure]],
  };

  factory Stroke.fromJson(Map<String, dynamic> json) => Stroke(
    (block: json['block'] as int, offset: json['offset'] as int),
    json['end'], Color(json['color']), json['width'], json['marker'],
    [for (final s in json['points']) (point: Offset(s[0], s[1]), pressure: s[2] as double)],
    anchorEnd: switch (json['anchorEnd']) {
      {'block': int block, 'offset': int offset} => (block: block, offset: offset),
      _ => null,
    },
    background: NoteBackground.values.where((style) => style.name == json['background']).firstOrNull,
    opposite: json['opposite'] == true,
    textHighlight: json['textHighlight'] == true,
    margin: json['margin'] ?? 0, group: json['group'],
  );
}

// Each undo entry sees a fixed prefix. Only the latest entry can extend the
// buffer, so writing after undo cannot change an earlier snapshot.
final class StrokeSnapshot extends UnmodifiableListView<Stroke> {
  final List<Stroke> _buffer;
  StrokeSnapshot._(this._buffer) : super(_buffer.take(_buffer.length));

  factory StrokeSnapshot.append(List<Stroke> previous, Stroke stroke) {
    final buffer = previous is StrokeSnapshot && previous.length == previous._buffer.length
        ? previous._buffer : [...previous];
    return StrokeSnapshot._(buffer..add(stroke));
  }

  bool extendsSnapshot(List<Stroke> previous) => previous is StrokeSnapshot &&
      identical(previous._buffer, _buffer) && previous.length < length;
}

class Trace {
  final Stroke stroke;
  final List<Sample> samples;
  late Rect bounds = boundsOf(samples);
  bool adjustedToPage = false;
  final double? highlightHeight;
  Trace(this.stroke, this.samples, {this.highlightHeight});

  // Rebase the displayed points, including any page-edge corrections, in the new glyph's units.
  Stroke reanchor(BookPage page, BookLine line, int glyph, int margin, int group, {Anchor? anchorEnd, bool? opposite}) =>
      Stroke._relative(page, line, glyph, samples, stroke.color, stroke.width, false, margin, null, group,
          anchorEnd: anchorEnd, background: stroke.background, opposite: opposite ?? stroke.opposite);

  Trace moved(BookPage page, Offset delta, int margin, {bool? opposite, int? group}) {
    final line = page.lines.firstWhere((l) => l.contains(stroke.anchor));
    final shifted = [for (final s in samples) (point: s.point + delta, pressure: s.pressure)];
    return Trace(Stroke._relative(page, line, stroke.anchor.offset, shifted, stroke.color,
        stroke.width, false, margin, null, group ?? stroke.group, anchorEnd: stroke.anchorEnd,
        background: stroke.background, opposite: opposite ?? stroke.opposite), shifted);
  }

  double get hitRadius => 9 + (highlightHeight ?? stroke.width) / 2;

  bool hit(Offset point) => distanceTo(point, stopWithin: hitRadius) < hitRadius;

  double distanceTo(Offset point, {double stopWithin = 0}) {
    if (!bounds.inflate(hitRadius).contains(point)) return double.infinity;
    var distance = double.infinity;
    var a = samples.first.point;
    for (final sample in samples) {
      final ab = sample.point - a;
      final ap = point - a;
      final t = ab.distanceSquared == 0 ? 0.0 :
          ((ap.dx * ab.dx + ap.dy * ab.dy) / ab.distanceSquared).clamp(0.0, 1.0);
      distance = math.min(distance, (ap - ab * t).distanceSquared);
      if (distance < stopWithin * stopWithin) break;
      a = sample.point;
    }
    return math.sqrt(distance);
  }
}

List<Trace> visibleInk(List<Stroke> strokes, BookPage page, {BookPage? facing}) {
  final traces = <Trace>[];
  final groups = <(Anchor, int, int?), Rect>{};
  for (final stroke in strokes) {
    for (final trace in stroke.project(stroke.opposite ? facing ?? page : page)) {
      traces.add(trace);
      if (stroke.rangeEnd == null) {
        groups.update(stroke.groupKey, (b) => b.expandToInclude(trace.bounds),
            ifAbsent: () => trace.bounds);
      }
    }
  }
  // Keep a margin note together if its word moves to the edge of a page.
  for (final trace in traces) {
    if (trace.stroke.rangeEnd != null) continue;
    final side = trace.stroke.margin;
    final box = groups[trace.stroke.groupKey]!;
    final left = side > 0 ? page.rightEdge : 0.0;
    final right = side < 0 ? page.margin : page.size.width;
    final scale = math.min(1.0, math.min((right - left) / math.max(1, box.width),
        page.size.height / math.max(1, box.height)));
    final target = Offset(
      box.left.clamp(left, math.max(left, right - box.width * scale)),
      box.top.clamp(0.0, math.max(0.0, page.size.height - box.height * scale)),
    );
    if (scale == 1 && target == box.topLeft) continue;
    for (var i = 0; i < trace.samples.length; i++) {
      final s = trace.samples[i];
      trace.samples[i] = (point: target + (s.point - box.topLeft) * scale, pressure: s.pressure);
    }
    trace.adjustedToPage = true;
    trace.bounds = boundsOf(trace.samples);
  }
  return traces;
}
