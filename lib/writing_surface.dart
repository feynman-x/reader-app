import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'anchor_editor.dart';
import 'ink.dart';
import 'layout.dart';

class WritingSurface extends StatefulWidget {
  const WritingSurface({
    super.key, required this.page, this.rightPage, required this.strokes, required this.tool,
    required this.color, required this.width, required this.onEdit,
    required this.onTurn, required this.onFocus, required this.hidden,
    required this.night,
  });

  final BookPage page;
  final BookPage? rightPage;
  final List<Stroke> strokes;
  final Tool tool;
  final Color color;
  final double width;
  final bool hidden, night;
  final ValueChanged<List<Stroke>> onEdit;
  final ValueChanged<int> onTurn;
  final VoidCallback onFocus;

  @override
  State<WritingSurface> createState() => _WritingSurfaceState();
}

class _WritingSurfaceState extends State<WritingSurface> {
  final _ink = _LiveInk();
  final _editor = AnchorEditor();
  final _clock = Stopwatch()..start();
  late Map<BookPage, List<Trace>> _traces;
  Offset _origin = Offset.zero;
  int? _pen;
  PointerDownEvent? _finger;
  int _rejectUntil = 0;
  bool _erase = false;
  Timer? _pause;
  BookPage? _notePage, _hintPage;
  Stroke? _lastStroke;

  @override
  void initState() {
    super.initState();
    _project();
  }

  void _project() {
    _traces = {
      for (final page in [widget.page, ?widget.rightPage]) page: visibleInk(widget.strokes, page),
    };
  }

  void _endNote() {
    _pause?.cancel();
    _lastStroke = null;
    _notePage = null;
    if (_hintPage != null) {
      _hintPage = null;
      _editor.clear();
    }
  }

  void _saveStroke() {
    final page = _ink.page!;
    final traces = _traces[page]!;
    final previous = _lastStroke;
    final stroke = Stroke.capture(page, _ink.samples, widget.color, widget.width,
        widget.tool == Tool.marker, traces, noteId: previous?.group ?? DateTime.now().microsecondsSinceEpoch);
    if (stroke.group == null) {
      _endNote();
      widget.onEdit([...widget.strokes, stroke]);
      return;
    }
    final next = [...widget.strokes, stroke];
    // Once a margin note extends into the text, let the whole group use the page width.
    if (previous != null && previous.margin != stroke.margin) {
      final line = page.lines.firstWhere((l) => l.contains(stroke.anchor));
      final visible = {for (final trace in traces) trace.stroke: trace};
      for (var i = next.length - 2; i >= 0 && next[i].groupKey == previous.groupKey; i--) {
        next[i] = visible[next[i]]!.reanchor(page, line, stroke.anchor.offset, 0, stroke.group!);
      }
    }
    _lastStroke = stroke;
    _notePage = page;
    widget.onEdit(next);
    _pause = Timer(const Duration(seconds: 2), () {
      _endNote();
      if (widget.strokes.lastOrNull != stroke) return;
      _editor.selectGroup(page, _traces[page]!, stroke);
      setState(() => _hintPage = page);
    });
  }

  @override
  void didUpdateWidget(WritingSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    final pageChanged = widget.page != oldWidget.page || widget.rightPage != oldWidget.rightPage;
    if (pageChanged || widget.hidden != oldWidget.hidden || widget.tool != oldWidget.tool ||
        (widget.strokes != oldWidget.strokes && (_lastStroke == null || widget.strokes.lastOrNull != _lastStroke))) {
      _endNote();
    }
    if (widget.hidden != oldWidget.hidden || widget.tool != oldWidget.tool) {
      _editor.clear();
      _reset();
    }
    if (pageChanged || widget.strokes != oldWidget.strokes) {
      _reset();
      _project();
      if (widget.tool == Tool.anchor) _editor.sync(_traces);
    }
  }

  @override
  void dispose() {
    _pause?.cancel();
    _editor.dispose();
    _ink.dispose();
    super.dispose();
  }

  bool _stylus(PointerEvent e) => e.kind == PointerDeviceKind.stylus ||
      e.kind == PointerDeviceKind.invertedStylus;

  void _guardPalm() {
    _finger = null;
    _rejectUntil = _clock.elapsedMilliseconds + 240;
  }

  void _down(PointerDownEvent e) {
    if (_pen != null) return;
    if (_stylus(e)) {
      _guardPalm();
      if (widget.hidden) return;
      final erasing = e.kind == PointerDeviceKind.invertedStylus ||
          (e.buttons & (kPrimaryStylusButton | kSecondaryStylusButton)) != 0;
      if (widget.tool == Tool.anchor && erasing) return;
      // Lock the stroke to its starting page. Touch gestures span the whole spread.
      final width = widget.page.size.width;
      final right = widget.rightPage != null && e.localPosition.dx >= context.size!.width / 2;
      _origin = Offset(right ? context.size!.width - width : 0, 0);
      if (!(Offset.zero & widget.page.size).contains(e.localPosition - _origin)) {
        if (widget.tool == Tool.anchor) _editor.clear();
        return;
      }
      _ink.page = right ? widget.rightPage : widget.page;
      _pen = e.pointer;
      if (widget.tool == Tool.anchor) {
        _editor.start(_ink.page!, e.localPosition - _origin);
        return;
      }
      _erase = widget.tool == Tool.eraser || erasing;
      if (_hintPage != null) {
        setState(_endNote);
      } else if (_erase || _ink.page != _notePage) {
        _endNote();
      } else {
        _pause?.cancel();
      }
      _sample(e);
    } else if (e.kind == PointerDeviceKind.touch &&
        _clock.elapsedMilliseconds >= _rejectUntil) {
      _finger = _finger == null ? e : null;
    }
  }

  void _sample(PointerEvent e) {
    final p = e.localPosition - _origin;
    if (widget.tool == Tool.anchor) return _editor.move(p);
    if (!(Offset.zero & _ink.page!.size).contains(p)) return;
    if (_erase) {
      final previous = _ink.erased.length;
      final a = _ink.eraser ?? p;
      final steps = math.max(1, ((p - a).distance / 6).ceil());
      for (var i = 1; i <= steps; i++) {
        final point = Offset.lerp(a, p, i / steps)!;
        for (final trace in _traces[_ink.page]!) {
          if (trace.hit(point)) _ink.erased.add(trace.stroke);
        }
      }
      if (_ink.erased.length != previous) _ink.revision.value++;
      _ink.eraser = p;
    } else {
      final pressure = e.pressureMax > 0 ? (e.pressure / e.pressureMax).clamp(0.0, 1.0) : .5;
      _ink.samples.add((point: p, pressure: pressure));
    }
    _ink.refresh();
  }

  void _up(PointerUpEvent e) {
    if (_pen == e.pointer) {
      _guardPalm();
      if (widget.tool == Tool.anchor) {
        final value = _editor.finish(e.localPosition - _origin, _traces[_ink.page]!, widget.strokes);
        if (value != null) widget.onEdit(value);
      } else if (_erase) {
        if (_ink.erased.isNotEmpty) {
          widget.onEdit(widget.strokes.where((s) => !_ink.erased.contains(s)).toList());
        }
      } else if (_ink.samples.isNotEmpty) {
        if ((_ink.samples.last.point - (e.localPosition - _origin)).distance > .5) _sample(e);
        _saveStroke();
      }
      _reset();
    } else if (e.pointer == _finger?.pointer) {
      final delta = e.localPosition - _finger!.localPosition;
      final duration = e.timeStamp - _finger!.timeStamp;
      _finger = null;
      if (delta.dx.abs() > 42 && delta.dx.abs() > delta.dy.abs() * 1.25) {
        widget.onTurn(delta.dx < 0 ? 1 : -1);
      } else if (delta.distance < 12 && duration.inMilliseconds < 430) {
        final ratio = e.localPosition.dx / context.size!.width;
        if (ratio < 1 / 3) {
          widget.onTurn(-1);
        } else if (ratio < 2 / 3) {
          widget.onFocus();
        } else {
          widget.onTurn(1);
        }
      }
    }
  }

  void _reset() {
    _pen = null;
    _finger = null;
    _ink.clear();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerHover: (e) { if (_stylus(e)) _guardPalm(); },
      onPointerDown: _down,
      onPointerMove: (e) { if (_pen == e.pointer) _sample(e); },
      onPointerUp: _up,
      onPointerCancel: (e) {
        if (_pen == e.pointer) _endNote();
        if (_pen == e.pointer && widget.tool == Tool.anchor) _editor.clear();
        if (_pen == e.pointer || _finger?.pointer == e.pointer) _reset();
      },
      child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween,
        textDirection: TextDirection.ltr,
        children: [
          for (final page in _traces.keys)
            SizedBox(width: page.size.width, child: ClipRect(child: Stack(
              alignment: Alignment.topLeft, fit: StackFit.expand, children: [
                RepaintBoundary(child: CustomPaint(painter: _InkPainter(_ink, widget, page,
                    _traces[page], widget.tool == Tool.anchor ? _editor : null))),
                RepaintBoundary(child: CustomPaint(painter: _InkPainter(_ink, widget, page))),
                if (_hintPage == page)
                  RepaintBoundary(child: AnchorHint(_editor, page, onEnd: () => setState(_endNote))),
                if (widget.tool == Tool.anchor && !widget.hidden)
                  RepaintBoundary(child: CustomPaint(painter: AnchorPainter(
                      _editor, page, Theme.of(context).colorScheme.primary))),
              ],
            ))),
        ],
      ),
    );
  }
}

class _LiveInk extends ChangeNotifier {
  BookPage? page;
  final samples = <Sample>[];
  final erased = <Stroke>{};
  final revision = ValueNotifier(0);
  Offset? eraser;
  void refresh() => notifyListeners();
  void clear() {
    page = null;
    samples.clear();
    if (erased.isNotEmpty) {
      erased.clear();
      revision.value++;
    }
    eraser = null;
    refresh();
  }

  @override
  void dispose() {
    revision.dispose();
    super.dispose();
  }
}

class _InkPainter extends CustomPainter {
  final _LiveInk ink;
  final WritingSurface surface;
  final BookPage page;
  final List<Trace>? traces;
  final AnchorEditor? editor;
  _InkPainter(this.ink, this.surface, this.page, [this.traces, this.editor])
      : super(repaint: traces == null ? ink : editor?.moving ?? ink.revision);

  @override
  void paint(Canvas canvas, Size size) {
    if (surface.hidden) return;
    void draw(List<Sample> samples, Color color, double width, bool marker) {
      if (samples.isEmpty) return;
      if (surface.night && color.computeLuminance() < .1) color = const Color(0xfff5edd8);
      final paint = Paint()
        ..color = marker ? color.withValues(alpha: .42) : color
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = width;
      var last = samples.first;
      if (samples.length == 1) {
        canvas.drawCircle(last.point, width / 2, paint);
        return;
      }
      if (marker) {
        final path = Path()..moveTo(last.point.dx, last.point.dy);
        for (final s in samples.skip(1)) {
          path.lineTo(s.point.dx, s.point.dy);
        }
        canvas.drawPath(path, paint..style = PaintingStyle.stroke);
      } else {
        for (final s in samples.skip(1)) {
          paint.strokeWidth = width * (.55 + (last.pressure + s.pressure) * .46);
          canvas.drawLine(last.point, s.point, paint);
          last = s;
        }
      }
    }

    if (traces != null) {
      for (final trace in traces!) {
        final stroke = trace.stroke;
        if (!ink.erased.contains(stroke) && editor?.moving.value.contains(trace) != true) {
          draw(trace.samples, stroke.color, stroke.width, stroke.marker);
        }
      }
      return;
    }
    if (ink.page != page) return;
    draw(ink.samples, surface.color, surface.width, surface.tool == Tool.marker);
    if (ink.eraser != null) {
      canvas.drawCircle(ink.eraser!, 10, Paint()..color = const Color(0x88ffffff));
      canvas.drawCircle(ink.eraser!, 10, Paint()
        ..style = PaintingStyle.stroke..color = const Color(0xff87938e));
    }
  }

  @override
  bool shouldRepaint(_InkPainter oldDelegate) => traces == null ||
      traces != oldDelegate.traces || editor != oldDelegate.editor || surface.night != oldDelegate.surface.night ||
      surface.hidden != oldDelegate.surface.hidden;
}
