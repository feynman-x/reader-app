import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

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
  final _clock = Stopwatch()..start();
  late Map<BookPage, List<Trace>> _traces;
  Offset _origin = Offset.zero;
  int? _pen;
  PointerDownEvent? _finger;
  int _rejectUntil = 0;
  bool _erase = false;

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

  @override
  void didUpdateWidget(WritingSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.page != oldWidget.page || widget.rightPage != oldWidget.rightPage ||
        widget.strokes != oldWidget.strokes || widget.hidden != oldWidget.hidden) {
      _reset();
      _project();
    }
  }

  @override
  void dispose() {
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
      // Lock the stroke to its starting page. Touch gestures span the whole spread.
      final width = widget.page.size.width;
      final right = widget.rightPage != null && e.localPosition.dx >= context.size!.width / 2;
      final gap = context.size!.width - width;
      _origin = Offset(widget.rightPage == null ? gap / 2 : right ? gap : 0, 0);
      if (!(Offset.zero & widget.page.size).contains(e.localPosition - _origin)) return;
      _ink.page = right ? widget.rightPage : widget.page;
      _pen = e.pointer;
      _erase = widget.tool == Tool.eraser || e.kind == PointerDeviceKind.invertedStylus ||
          (e.buttons & (kPrimaryStylusButton | kSecondaryStylusButton)) != 0;
      _sample(e);
    } else if (e.kind == PointerDeviceKind.touch &&
        _clock.elapsedMilliseconds >= _rejectUntil) {
      _finger = _finger == null ? e : null;
    }
  }

  void _sample(PointerEvent e) {
    final p = e.localPosition - _origin;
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
      if (_erase) {
        if (_ink.erased.isNotEmpty) {
          widget.onEdit(widget.strokes.where((s) => !_ink.erased.contains(s)).toList());
        }
      } else if (_ink.samples.isNotEmpty) {
        if ((_ink.samples.last.point - (e.localPosition - _origin)).distance > .5) _sample(e);
        final stroke = Stroke.capture(_ink.page!, _ink.samples, widget.color,
            widget.width, widget.tool == Tool.marker, _traces[_ink.page]!);
        widget.onEdit([...widget.strokes, stroke]);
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
        if (ratio < .24 || ratio > .76) {
          widget.onTurn(ratio < .24 ? -1 : 1);
        } else {
          widget.onFocus();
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
        if (_pen == e.pointer || _finger?.pointer == e.pointer) _reset();
      },
      child: Row(mainAxisAlignment: _traces.length == 2 ? MainAxisAlignment.spaceBetween : MainAxisAlignment.center,
        textDirection: TextDirection.ltr,
        children: [
          for (final page in _traces.keys)
            SizedBox(width: page.size.width, child: ClipRect(child: Stack(
              alignment: Alignment.topLeft, fit: StackFit.expand, children: [
                RepaintBoundary(child: CustomPaint(painter: _InkPainter(_ink, widget, page, _traces[page]))),
                RepaintBoundary(child: CustomPaint(painter: _InkPainter(_ink, widget, page))),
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
  _InkPainter(this.ink, this.surface, this.page, [this.traces])
      : super(repaint: traces == null ? ink : ink.revision);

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
        if (!ink.erased.contains(stroke)) {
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
      traces != oldDelegate.traces || surface.night != oldDelegate.surface.night ||
      surface.hidden != oldDelegate.surface.hidden;
}
