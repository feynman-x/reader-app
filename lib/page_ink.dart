part of 'writing_surface.dart';

typedef _Notes = Map<(Anchor, int, int?), (Stroke, Rect)>;

bool _includeNote(_Notes notes, Trace trace) {
  final stroke = trace.stroke;
  if (stroke.marker || stroke.rangeEnd != null) return false;
  final key = stroke.groupKey;
  final prior = notes[key];
  final box = trace.bounds.inflate(stroke.width / 2);
  final bounds = prior == null ? box : prior.$2.expandToInclude(box);
  if (bounds == prior?.$2) return false;
  notes[key] = (prior?.$1 ?? stroke, bounds);
  return true;
}

_Notes _visibleNotes(Iterable<Trace> traces) {
  final notes = _Notes();
  for (final trace in traces) {
    _includeNote(notes, trace);
  }
  return notes;
}

// The page owns the projected vectors. The same grid narrows hit tests and
// limits raster updates to the tiles touched by a new stroke.
class _PageInk {
  final BookPage page;
  final BookPage? facing;
  BookPage source(Stroke stroke) => stroke.opposite ? facing ?? page : page;
  final List<Trace> traces;
  final notes = _Notes();
  final _adjusted = <(Anchor, int, int?)>{};
  final _tiles = <(int, int), _InkTile>{};
  int linkRevision = 0;
  bool hasBackground = false;
  bool hasFacingNotes = false;
  (Anchor, int, int?)? activeNote;
  ui.Image? links;
  (double, Color)? linkStyle;
  (double, bool)? _style;

  _PageInk(this.page, this.traces, this.facing) {
    for (final trace in traces) {
      _index(trace);
    }
  }

  static const _side = 128.0;
  static int _cell(double coordinate) => (coordinate / _side).floor();

  void _index(Trace trace) {
    if (_includeNote(notes, trace)) {
      if (facing != null && trace.stroke.opposite) hasFacingNotes = true;
      if (trace.stroke.background != null) hasBackground = true;
      linkRevision++;
      if (activeNote != trace.stroke.groupKey) {
        activeNote = trace.stroke.groupKey;
        links?.dispose();
        links = null;
      }
    }
    if (trace.adjustedToPage) _adjusted.add(trace.stroke.groupKey);
    final radius = math.max(trace.hitRadius, trace.stroke.width * .75);
    final box = trace.bounds.inflate(radius).intersect(Offset.zero & page.size);
    if (box.isEmpty) return;
    for (var y = _cell(box.top); y <= _cell(box.bottom); y++) {
      for (var x = _cell(box.left); x <= _cell(box.right); x++) {
        (_tiles[(x, y)] ??= _InkTile()).traces.add(trace);
      }
    }
  }

  List<Trace> near(Offset point) => _tiles[(_cell(point.dx), _cell(point.dy))]?.traces ?? const [];

  // A group shifted or scaled to fit the page needs a new projection.
  bool append(Stroke stroke) {
    if (_adjusted.contains(stroke.groupKey)) return false;
    final trace = stroke.project(source(stroke)).single;
    final box = trace.bounds;
    if (stroke.rangeEnd == null && (box.left < (stroke.margin > 0 ? page.rightEdge : 0) ||
        box.right > (stroke.margin < 0 ? page.margin : page.size.width) ||
        box.top < 0 || box.bottom > page.size.height)) {
      return false;
    }
    traces.add(trace);
    _index(trace);
    return true;
  }

  void paint(Canvas canvas, double ratio, bool night, void Function(Canvas, Trace) draw,
      bool Function(Trace)? hidden) {
    if (traces.length < 32) {
      for (final trace in traces) {
        if (hidden?.call(trace) != true) draw(canvas, trace);
      }
      return;
    }
    if (_style != (ratio, night)) {
      _clearTiles();
      _style = (ratio, night);
    }
    // Snap shared tile edges to the same physical pixel, including at fractional DPR.
    double edge(int index, double limit) => (math.min(index * _side, limit) * ratio).ceilToDouble();
    final paint = Paint()..filterQuality = FilterQuality.none;
    canvas.save();
    canvas.scale(1 / ratio);
    for (final entry in _tiles.entries) {
      final (x, y) = entry.key;
      final rect = Rect.fromLTRB(edge(x, page.size.width), edge(y, page.size.height),
          edge(x + 1, page.size.width), edge(y + 1, page.size.height));
      if (!rect.isEmpty) entry.value.paint(canvas, rect, ratio, paint, draw, hidden);
    }
    canvas.restore();
  }

  void _clearTiles() {
    for (final tile in _tiles.values) {
      tile.clear();
    }
  }

  void dispose() {
    _clearTiles();
    links?.dispose();
    links = null;
  }
}

class _InkTile {
  final traces = <Trace>[];
  ui.Image? _image;
  int _drawn = 0;

  void clear() {
    _image?.dispose();
    _image = null;
    _drawn = 0;
  }

  void paint(Canvas canvas, Rect rect, double ratio, Paint paint, void Function(Canvas, Trace) draw,
      bool Function(Trace)? hidden) {
    // Erasing and moving are reversible previews. Keep the original tile intact.
    if (hidden != null && traces.any(hidden)) {
      canvas.save();
      canvas.clipRect(rect, doAntiAlias: false);
      canvas.scale(ratio);
      for (final trace in traces) {
        if (!hidden(trace)) draw(canvas, trace);
      }
      canvas.restore();
      return;
    }
    if (_drawn < traces.length) {
      final recorder = ui.PictureRecorder();
      final tile = Canvas(recorder);
      if (_image != null) tile.drawImage(_image!, Offset.zero, paint);
      tile.translate(-rect.left, -rect.top);
      tile.scale(ratio);
      for (var i = _drawn; i < traces.length; i++) {
        draw(tile, traces[i]);
      }
      final picture = recorder.endRecording();
      final image = picture.toImageSync(rect.width.toInt(), rect.height.toInt());
      picture.dispose();
      _image?.dispose();
      _image = image;
      _drawn = traces.length;
    }
    canvas.drawImage(_image!, rect.topLeft, paint);
  }
}
