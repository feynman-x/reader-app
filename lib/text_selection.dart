import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'ink.dart';
import 'layout.dart';

typedef _Glyph = ({int row, int offset});

// Rows are in reading order. Their x offsets place both pages in surface coordinates.
class PageSelection {
  final List<({BookLine line, double x})> _rows;
  final double _pageWidth;
  _Glyph _fixed, _moving;
  Offset _shift = Offset.zero;

  PageSelection._(this._rows, this._pageWidth, this._fixed) : _moving = _fixed;

  static PageSelection? start(BookPage left, BookPage? right, double width, Offset point) {
    final rows = [
      for (final page in [left, ?right])
        for (final line in page.lines)
          if (line.paragraph != null)
            (line: line, x: page == left ? 0.0 : width - page.size.width),
    ];
    for (final (i, row) in rows.indexed) {
      final local = point.translate(-row.x, 0);
      if (!row.line.box.contains(local)) continue;
      final offset = row.line.nearestGlyph(local.dx);
      if (row.line.glyphText(offset).trim().isEmpty) return null;
      return PageSelection._(rows, left.size.width, (row: i, offset: offset));
    }
    return null;
  }

  // A note stays on the page of its first glyph, even if the range wraps onto the next page.
  factory PageSelection.forNote(BookPage page, BookLine line, int offset, Anchor? end) {
    final rows = [for (final l in page.lines) if (l.paragraph != null) (line: l, x: 0.0)];
    final selection = PageSelection._(rows, page.size.width,
        (row: rows.indexWhere((row) => row.line == line), offset: offset));
    if (end != null) {
      final last = rows.indexWhere((row) => row.line.contains(end));
      selection._moving = last < 0
          ? (row: rows.length - 1, offset: rows.last.line.end - 1)
          : (row: last, offset: end.offset);
    }
    return selection;
  }

  BookLine get firstLine => _rows[_first.row].line;
  int get firstOffset => _first.offset;
  Anchor? get lastAnchor => _first == _last ? null :
      (block: _rows[_last.row].line.block, offset: _last.offset);

  bool get _backward => _moving.row < _fixed.row ||
      (_moving.row == _fixed.row && _moving.offset < _fixed.offset);
  _Glyph get _first => _backward ? _moving : _fixed;
  _Glyph get _last => _backward ? _fixed : _moving;

  Rect _box(_Glyph glyph) {
    final row = _rows[glyph.row];
    final box = row.line.glyphBox(glyph.offset);
    return Rect.fromCenter(center: box.center.translate(row.x, 0),
        width: box.width, height: row.line.unit * 1.18);
  }

  Offset get startHandle => _box(_first).topLeft.translate(0, -7);
  Offset get endHandle => _box(_last).bottomRight.translate(0, 7);

  bool grab(Offset point, {bool stylus = false}) {
    final a = (point - startHandle).distance;
    final b = (point - endHandle).distance;
    if (math.min(a, b) > (stylus ? 9 : 24)) return false;
    final first = _first, last = _last;
    _moving = a < b ? first : last;
    _fixed = a < b ? last : first;
    _shift = _box(_moving).center - point;
    if (stylus) _shift = Offset(0, _shift.dy / 2);
    return true;
  }

  void move(Offset finger) {
    final point = finger + _shift;
    var best = double.infinity;
    var nearest = 0;
    for (final (i, row) in _rows.indexed) {
      final box = row.line.box;
      final x = point.dx - row.x;
      final dy = point.dy - point.dy.clamp(box.top, box.bottom);
      final dx = x - x.clamp(0.0, _pageWidth);
      final distance = dx.abs() + dy.abs();
      if (distance >= best) continue;
      best = distance;
      nearest = i;
    }
    final row = _rows[nearest];
    _moving = (row: nearest, offset: row.line.nearestTextGlyph(point.dx - row.x));
  }

  Iterable<Rect> get boxes sync* {
    for (var i = _first.row; i <= _last.row; i++) {
      final line = _rows[i].line;
      final a = i == _first.row ? _first.offset : line.start;
      final b = i == _last.row ? _last.offset : line.end - 1;
      yield _box((row: i, offset: a)).expandToInclude(_box((row: i, offset: b)));
    }
  }

  Iterable<({BookLine line, int start, int end})> get _ranges sync* {
    for (var i = _first.row; i <= _last.row; i++) {
      final line = _rows[i].line;
      final start = i == _first.row ? _first.offset : line.start;
      while (i < _last.row && _rows[i + 1].line.block == line.block) {
        i++;
      }
      final end = i == _last.row
          ? _last.offset + line.glyphText(_last.offset).length : _rows[i].line.end;
      yield (line: line, start: start, end: end);
    }
  }

  String get text => _ranges.map((r) => r.line.text.substring(r.start, r.end).trimLeft()).join('\n');

  List<Stroke> highlights(Color color) => [
    for (final r in _ranges)
      Stroke((block: r.line.block, offset: r.start), r.end, color, r.line.unit, true,
          const [(point: Offset.zero, pressure: 1.0), (point: Offset(1, 0), pressure: 1.0)],
          textHighlight: true),
  ];
}
