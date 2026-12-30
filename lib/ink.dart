import 'dart:math' as math;
import 'dart:ui';

import 'layout.dart';

enum Tool { pen, marker, eraser }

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
  final int? rangeEnd;
  final int margin;
  final Color color;
  final double width;
  final bool marker;
  final List<Sample> points;

  Stroke(this.anchor, this.rangeEnd, this.color, this.width, this.marker, this.points,
      {this.margin = 0});

  static Offset _origin(BookPage page, Rect glyph, int margin, bool range) {
    if (margin < 0) return Offset(page.margin, glyph.center.dy);
    if (margin > 0) return Offset(page.rightEdge, glyph.center.dy);
    return range ? glyph.centerLeft : glyph.center;
  }

  factory Stroke.capture(BookPage page, List<Sample> samples, Color color,
      double width, bool marker, List<Trace> existing) {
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
    var glyph = line.nearestGlyph(isRange ? box.left : box.center.dx);
    if (isRange) {
      final last = line.nearestGlyph(box.right);
      if (last > glyph) end = last + 1;
    } else {
      // Adjacent strokes in a handwritten word share one glyph anchor.
      for (final trace in existing.reversed) {
        if (trace.stroke.rangeEnd != null || trace.stroke.marker != marker ||
            trace.stroke.margin != margin) {
          continue;
        }
        if (trace.bounds.inflate(12).overlaps(box.inflate(.5))) {
          final previous = trace.stroke.anchor;
          final match = page.lines.where((l) => l.contains(previous)).firstOrNull;
          if (match != null && match.block == line.block) {
            line = match;
            glyph = previous.offset;
            break;
          }
        }
      }
    }
    final firstBox = line.glyphBox(glyph);
    final origin = _origin(page, firstBox, margin, end != null);
    final span = end == null ? line.unit : line.glyphBox(end - 1).right - origin.dx;
    return Stroke((block: line.block, offset: glyph), end, color, width, marker, [
      for (final s in samples)
        (point: Offset((s.point.dx - origin.dx) / math.max(span, .01),
            (s.point.dy - origin.dy) / line.unit), pressure: s.pressure),
    ], margin: margin);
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
      ]);
    }
  }

  Map<String, dynamic> toJson() => {
    'block': anchor.block, 'offset': anchor.offset, 'end': rangeEnd,
    'margin': margin,
    'color': color.toARGB32(), 'width': width, 'marker': marker,
    'points': [for (final s in points) [s.point.dx, s.point.dy, s.pressure]],
  };

  factory Stroke.fromJson(Map<String, dynamic> json) => Stroke(
    (block: json['block'] as int, offset: json['offset'] as int),
    json['end'], Color(json['color']), json['width'], json['marker'],
    [for (final s in json['points']) (point: Offset(s[0], s[1]), pressure: s[2] as double)],
    margin: json['margin'] ?? 0,
  );
}

class Trace {
  final Stroke stroke;
  final List<Sample> samples;
  late Rect bounds = boundsOf(samples);
  Trace(this.stroke, this.samples);

  bool hit(Offset point) {
    final radius = 9 + stroke.width / 2;
    if (!bounds.inflate(radius).contains(point)) return false;
    var a = samples.first.point;
    for (final sample in samples) {
      final ab = sample.point - a;
      final ap = point - a;
      final t = ab.distanceSquared == 0 ? 0.0 :
          ((ap.dx * ab.dx + ap.dy * ab.dy) / ab.distanceSquared).clamp(0.0, 1.0);
      if ((ap - ab * t).distance < radius) return true;
      a = sample.point;
    }
    return false;
  }
}

List<Trace> visibleInk(List<Stroke> strokes, BookPage page) {
  final traces = <Trace>[];
  final groups = <(Anchor, int), Rect>{};
  for (final stroke in strokes) {
    for (final trace in stroke.project(page)) {
      traces.add(trace);
      if (stroke.rangeEnd == null) {
        groups.update((stroke.anchor, stroke.margin), (b) => b.expandToInclude(trace.bounds),
            ifAbsent: () => trace.bounds);
      }
    }
  }
  // Keep a margin note together if its word moves to the edge of a page.
  for (final trace in traces) {
    if (trace.stroke.rangeEnd != null) continue;
    final side = trace.stroke.margin;
    final box = groups[(trace.stroke.anchor, side)]!;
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
    trace.bounds = boundsOf(trace.samples);
  }
  return traces;
}
