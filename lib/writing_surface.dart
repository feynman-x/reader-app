import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'anchor_editor.dart';
import 'ink.dart';
import 'layout.dart';
import 'text_selection.dart';

class WritingSurface extends StatefulWidget {
  const WritingSurface({
    super.key, required this.page, this.rightPage, required this.strokes, required this.tool,
    required this.color, required this.width, required this.onEdit,
    required this.onTurn, required this.onFocus, required this.hidden,
    required this.night, this.toolbar, this.barsVisible = false, this.highlightColor = const Color(0xfff3c431),
  });

  final BookPage page;
  final BookPage? rightPage;
  final Widget? toolbar;
  final List<Stroke> strokes;
  final Tool tool;
  final Color color;
  final double width;
  final bool hidden, night, barsVisible;
  final Color highlightColor;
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
  late List<Stroke> _strokes;
  late Map<BookPage, List<Trace>> _traces;
  Offset _origin = Offset.zero;
  int? _pen;
  PointerDownEvent? _finger;
  Timer? _hold;
  PageSelection? _selection;
  int _rejectUntil = 0;
  bool _erase = false;
  Timer? _pause;
  BookPage? _notePage, _hintPage;
  Stroke? _lastStroke;
  bool _joined = false;
  bool _quickEdit = false;
  bool get _editing => _quickEdit || widget.tool == Tool.anchor;
  PointerDownEvent? _tapDown;
  Timer? _tapTimer;
  Duration? _dotTime;
  ({BookPage page, Offset point, Duration up, Stroke stroke, VoidCallback? single})? _pendingTap;

  @override
  void initState() {
    super.initState();
    _strokes = widget.strokes;
    _project();
  }

  void _project() {
    _traces = {
      for (final page in [widget.page, ?widget.rightPage]) page: visibleInk(_strokes, page),
    };
  }

  // More than one stroke can arrive before the reader rebuilds. Advance the
  // local snapshot immediately so the next pen event sees every completed edit.
  void _commit(List<Stroke> next, {Stroke? appended}) {
    _strokes = next;
    if (appended == null || !_appendStroke(_notePage!, appended)) _project();
    widget.onEdit(next);
  }

  // A group shifted or scaled to fit the page needs a full projection.
  bool _appendStroke(BookPage page, Stroke stroke) {
    final traces = _traces[page]!;
    if (traces.any((t) => t.adjustedToPage && t.stroke.groupKey == stroke.groupKey)) return false;
    final trace = stroke.project(page).single;
    final box = trace.bounds;
    if (box.left < (stroke.margin > 0 ? page.rightEdge : 0) ||
        box.right > (stroke.margin < 0 ? page.margin : page.size.width) ||
        box.top < 0 || box.bottom > page.size.height) {
      return false;
    }
    _traces[page] = [...traces, trace];
    return true;
  }

  void _endNote() {
    _pause?.cancel();
    _lastStroke = null;
    _dotTime = null;
    _joined = false;
    _notePage = null;
    if (_hintPage != null) {
      _hintPage = null;
      _editor.clear();
    }
  }

  Stroke? _nearbyNote(BookPage page, List<Trace> traces, Stroke stroke, List<Sample> samples) {
    final box = boundsOf(samples).inflate(stroke.width / 2);
    final match = AnchorEditor.mergeCandidate(box, _noteBounds(traces), (group) => group.$2,
        eligible: (group) => group.$1.groupKey != _lastStroke?.groupKey &&
            page.lines.any((line) => line.paragraph != null && line.contains(group.$1.anchor)));
    return match?.$1;
  }

  void _saveStroke(BookPage page, List<Sample> samples) {
    final traces = _traces[page]!;
    final previous = _lastStroke;
    var stroke = Stroke.capture(page, samples, widget.color, widget.width,
        widget.tool == Tool.marker, traces, noteId: previous?.group ?? DateTime.now().microsecondsSinceEpoch);
    // Lock the first matching group so a later stroke cannot fuse two old notes.
    final target = _joined || stroke.marker || stroke.rangeEnd != null
        ? null : _nearbyNote(page, traces, stroke, samples);
    // A text note can be moved over an illustration.
    final continueOverImage = _joined && stroke.group == null && !stroke.marker && stroke.rangeEnd == null;
    if (stroke.group == null && target == null && !continueOverImage) {
      _endNote();
      _commit([..._strokes, stroke]);
      return;
    }
    final next = [..._strokes];
    final reanchor = target != null || continueOverImage || (previous != null && previous.margin != stroke.margin);
    if (reanchor) {
      final anchor = target ?? previous!;
      final line = page.lines.firstWhere((l) => l.contains(anchor.anchor));
      final margin = anchor.margin == stroke.margin ? stroke.margin : 0;
      final id = anchor.group ?? stroke.group ?? DateTime.now().microsecondsSinceEpoch;
      Stroke attach(Trace trace) => trace.reanchor(page, line, anchor.anchor.offset, margin, id,
          anchorEnd: anchor.anchorEnd);
      final visible = {for (final trace in traces) trace.stroke: trace};
      for (var i = 0; i < next.length; i++) {
        final key = next[i].groupKey;
        if ((key == previous?.groupKey && (target != null || anchor.margin != margin)) ||
            (key == target?.groupKey && (anchor.margin != margin || anchor.group == null))) {
          final trace = visible[next[i]];
          if (trace != null && !trace.stroke.marker && trace.stroke.rangeEnd == null) next[i] = attach(trace);
        }
      }
      stroke = attach(Trace(stroke, samples));
      _joined = _joined || target != null;
    }
    next.add(stroke);
    _lastStroke = stroke;
    _notePage = page;
    _commit(next, appended: reanchor ? null : stroke);
    _pause?.cancel();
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
    if (pageChanged || widget.strokes != _strokes || widget.hidden != oldWidget.hidden ||
        widget.tool != oldWidget.tool) {
      _finishTap(cancel: true);
    }
    if (widget.hidden != oldWidget.hidden || widget.tool != oldWidget.tool || (pageChanged && _quickEdit)) {
      _quickEdit = false;
      _editor.clear();
      _reset();
    }
    if (pageChanged || widget.strokes != _strokes) {
      _reset();
      _strokes = widget.strokes;
      _project();
      if (_editing) _editor.sync(_traces);
      if (!_editor.hasSelection) _quickEdit = false;
    }
  }

  @override
  void dispose() {
    _pause?.cancel();
    _tapTimer?.cancel();
    _hold?.cancel();
    _editor.dispose();
    _ink.dispose();
    super.dispose();
  }

  bool _stylus(PointerEvent e) => e.kind == PointerDeviceKind.stylus ||
      e.kind == PointerDeviceKind.invertedStylus;

  void _guardPalm() {
    _hold?.cancel();
    if (_finger != null && _selection != null) _dismiss();
    _finger = null;
    _rejectUntil = _clock.elapsedMilliseconds + 240;
  }

  void _finishTap({bool cancel = false}) {
    _tapTimer?.cancel();
    final tap = _pendingTap;
    _pendingTap = null;
    if (!cancel) tap?.single?.call();
  }

  // Only short taps on editable ink compete with writing. A drag is never delayed.
  bool _handleTap(PointerUpEvent e) {
    final down = _tapDown;
    if (down == null || e.timeStamp - down.timeStamp > kDoubleTapTimeout ||
        (e.localPosition - down.localPosition).distance >= 4) {
      return false;
    }
    final page = _ink.page!;
    final point = down.localPosition - _origin;
    final traces = _traces[page]!;
    final hit = AnchorEditor.hitTest(page, point, traces);
    if (hit == null) return false;
    // Protect a run of adjacent dots without blocking a deliberate repeat at the same point.
    if (_pendingTap == null && _dotTime != null && down.timeStamp - _dotTime! < kDoubleTapTimeout &&
        hit.stroke == _lastStroke && (hit.bounds.center - point).distance > .5) {
      return false;
    }
    final previous = _pendingTap;
    if (previous != null && previous.stroke.groupKey == hit.stroke.groupKey) {
      _finishTap(cancel: true);
      _endNote();
      _editor.clear();
      _editor.selectGroup(page, traces, hit.stroke);
      setState(() => _quickEdit = true);
      return true;
    }
    _finishTap();
    VoidCallback? single;
    if (!_quickEdit) {
      if (_erase) {
        final erased = _ink.erased.toSet();
        single = () => _commit(_strokes.where((s) => !erased.contains(s)).toList());
      } else {
        final samples = _ink.samples.toList();
        single = () => _saveStroke(page, samples);
      }
    }
    _pendingTap = (page: page, point: point, up: e.timeStamp, stroke: hit.stroke, single: single);
    _tapTimer = Timer(kDoubleTapTimeout, _finishTap);
    return true;
  }

  void _down(PointerDownEvent e) {
    if (_pen != null) return;
    if (_stylus(e)) {
      _guardPalm();
      if (_selection != null) _dismiss();
      if (widget.hidden) return;
      final erasing = e.kind == PointerDeviceKind.invertedStylus ||
          (e.buttons & (kPrimaryStylusButton | kSecondaryStylusButton)) != 0;
      if (_editing && erasing) return;
      // Lock the stroke to its starting page. Touch gestures span the whole spread.
      final width = widget.page.size.width;
      final right = widget.rightPage != null && e.localPosition.dx >= context.size!.width / 2;
      _origin = Offset(right ? context.size!.width - width : 0, 0);
      if (!(Offset.zero & widget.page.size).contains(e.localPosition - _origin)) {
        if (_editing) _editor.clear();
        if (_quickEdit) setState(() => _quickEdit = false);
        return;
      }
      _ink.page = right ? widget.rightPage : widget.page;
      _pen = e.pointer;
      final tap = _pendingTap;
      if (tap != null) {
        if (erasing || tap.page != _ink.page || e.timeStamp - tap.up > kDoubleTapTimeout ||
            (e.localPosition - _origin - tap.point).distance > 16) {
          _finishTap();
        } else {
          _tapTimer?.cancel();
        }
      }
      if (!erasing && widget.tool != Tool.anchor) _tapDown = e;
      if (_editing) {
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
      _finishTap();
      _hold?.cancel();
      _finger = _finger == null ? e : null;
      if (_finger == null) {
        if (_selection != null) _dismiss();
        return;
      }
      final selection = _selection;
      if (selection != null) {
        if (!selection.grab(e.localPosition)) {
          _finger = null;
          _dismiss();
        } else {
          setState(() {});
        }
        return;
      }
      _hold = Timer(kLongPressTimeout, () => _selectText(e.localPosition));
    }
  }

  void _selectText(Offset point) {
    final value = PageSelection.start(widget.page, widget.rightPage, context.size!.width, point);
    if (value == null) return;
    _endNote();
    _editor.clear();
    _quickEdit = false;
    setState(() => _selection = value);
  }

  void _sample(PointerEvent e) {
    final p = e.localPosition - _origin;
    if (_tapDown != null && (e.localPosition - _tapDown!.localPosition).distance >= 4) {
      _tapDown = null;
      _finishTap();
      _pause?.cancel();
    }
    if (_editing) return _editor.move(p, _traces[_ink.page]!);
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
      final handled = _handleTap(e);
      if (!handled) _finishTap();
      if (_editing) {
        final value = _editor.finish(e.localPosition - _origin, _traces[_ink.page]!, _strokes,
            handleTap: !handled);
        if (value != null) widget.onEdit(value);
        if (_quickEdit && !_editor.hasSelection) setState(() => _quickEdit = false);
      } else if (!handled && _erase) {
        if (_ink.erased.isNotEmpty) {
          _commit(_strokes.where((s) => !_ink.erased.contains(s)).toList());
        }
      } else if (!handled && _ink.samples.isNotEmpty) {
        if ((_ink.samples.last.point - (e.localPosition - _origin)).distance > .5) _sample(e);
        _saveStroke(_ink.page!, _ink.samples);
        _dotTime = _ink.samples.length == 1 ? e.timeStamp : null;
      }
      _reset();
    } else if (e.pointer == _finger?.pointer) {
      final delta = e.localPosition - _finger!.localPosition;
      final duration = e.timeStamp - _finger!.timeStamp;
      _hold?.cancel();
      if (_selection != null) {
        setState(() => _finger = null);
        return;
      }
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
    _hold?.cancel();
    _selection = null;
    _pen = null;
    _tapDown = null;
    _finger = null;
    _ink.clear();
  }

  // Keep completed strokes in a stable layer while the next batch fills up.
  Widget _savedInk(BookPage page) {
    final traces = _traces[page]!;
    final split = traces.length ~/ 24 * 24;
    final editor = _editing ? _editor : null;
    return Stack(alignment: Alignment.topLeft, fit: StackFit.expand, children: [
      if (split > 0)
        RepaintBoundary(child: CustomPaint(isComplex: true, painter: _InkPainter(
            _ink, widget, page, traces.sublist(0, split), editor))),
      RepaintBoundary(child: CustomPaint(painter: _InkPainter(
          _ink, widget, page, traces.sublist(split), editor))),
    ]);
  }

  Widget _surface() {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerHover: (e) { if (_stylus(e)) _guardPalm(); },
      onPointerDown: _down,
      onPointerMove: (e) {
        if (_pen == e.pointer) _sample(e);
        if (_finger?.pointer != e.pointer) return;
        if (_selection != null) {
          setState(() => _selection!.move(e.localPosition));
        } else if ((e.localPosition - _finger!.localPosition).distance > kTouchSlop) {
          _hold?.cancel();
        }
      },
      onPointerUp: _up,
      onPointerCancel: (e) {
        if (_pen == e.pointer) {
          _finishTap();
          _endNote();
          if (_editing) _editor.clear();
          if (_quickEdit) setState(() => _quickEdit = false);
        }
        if (_pen == e.pointer || _finger?.pointer == e.pointer) {
          if (_selection != null) _dismiss();
          _reset();
        }
      },
      child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween,
        textDirection: TextDirection.ltr,
        children: [
          for (final page in _traces.keys)
            SizedBox(width: page.size.width, child: ClipRect(child: Stack(
              alignment: Alignment.topLeft, fit: StackFit.expand, children: [
                if (!widget.hidden)
                  RepaintBoundary(child: CustomPaint(painter: _NoteLinks(page, _traces[page]!, _ink,
                      _editing ? _editor : null,
                      Theme.of(context).colorScheme.primary))),
                _savedInk(page),
                RepaintBoundary(child: CustomPaint(painter: _InkPainter(_ink, widget, page))),
                if (_hintPage == page)
                  RepaintBoundary(child: AnchorHint(_editor, page, onEnd: () => setState(_endNote))),
                if (_editing && !widget.hidden)
                  RepaintBoundary(child: ValueListenableBuilder(
                    valueListenable: _editor.mergeTarget,
                    builder: (context, target, _) => TweenAnimationBuilder<double>(
                      key: ObjectKey(target),
                      duration: target == null || MediaQuery.disableAnimationsOf(context)
                          ? Duration.zero : const Duration(milliseconds: 220),
                      tween: Tween(begin: 0, end: target == null ? 0 : 1),
                      curve: Curves.easeOutCubic,
                      builder: (_, t, _) => CustomPaint(painter: AnchorPainter(
                          _editor, page, Theme.of(context).colorScheme.primary, fusion: t)),
                    ),
                  )),
              ],
            ))),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Stack(alignment: Alignment.topLeft, fit: StackFit.expand, children: [
      TapRegion(onTapOutside: (_) => _finishTap(), child: _surface()),
      // The floating toolbar can otherwise cover either selection handle or the menu.
      if (_selection == null && widget.toolbar != null) widget.toolbar!,
      if (_selection case final selection?) ...[
        for (final box in selection.boxes)
          Positioned.fromRect(rect: box, child: const IgnorePointer(
              child: ColoredBox(color: Color(0x554598ef)))),
        for (final handle in [selection.startHandle, selection.endHandle])
          Positioned(left: handle.dx - 8, top: handle.dy - 8, child: IgnorePointer(
            child: DecoratedBox(decoration: BoxDecoration(shape: BoxShape.circle,
              color: Theme.of(context).colorScheme.primary), child: const SizedBox.square(dimension: 16)),
          )),
        if (_finger == null)
          LayoutBuilder(builder: (_, constraints) => _menu(selection, constraints.biggest)),
      ],
    ]);
  }

  void _dismiss() => setState(() => _selection = null);

  Widget _menu(PageSelection selection, Size size) {
    final start = selection.startHandle, end = selection.endHandle;
    final top = widget.barsVisible ? 72.0 : 4.0;
    final bottom = size.height - (widget.barsVisible ? 166.0 : 52.0);
    final y = start.dy - 64 >= top ? start.dy - 64 : end.dy + 16;
    final x = ((start.dx + end.dx) / 2 - 96).clamp(0.0, math.max(0.0, size.width - 192)).toDouble();
    return Stack(children: [
      Positioned(left: x, top: y.clamp(top, math.max(top, bottom)), child: Material(
        elevation: 5, borderRadius: BorderRadius.circular(16),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          TextButton(onPressed: () {
            final marks = selection.highlights(widget.highlightColor);
            _dismiss();
            widget.onEdit([...widget.strokes, ...marks]);
          }, child: const Text('高亮')),
          TextButton(onPressed: () {
            Clipboard.setData(ClipboardData(text: selection.text));
            _dismiss();
          }, child: const Text('复制')),
          TextButton(onPressed: _dismiss, child: const Text('取消')),
        ]),
      )),
    ]);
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

Iterable<(Stroke, Rect)> _noteBounds(Iterable<Trace> traces) {
  final groups = <(Anchor, int, int?), (Stroke, Rect)>{};
  for (final trace in traces) {
    final other = trace.stroke;
    if (other.marker || other.rangeEnd != null) continue;
    final bounds = trace.bounds.inflate(other.width / 2);
    final prior = groups[other.groupKey];
    groups[other.groupKey] = prior == null ? (other, bounds) : (prior.$1, prior.$2.expandToInclude(bounds));
  }
  return groups.values;
}

class _NoteLinks extends CustomPainter {
  final BookPage page;
  final List<Trace> traces;
  final _LiveInk ink;
  final AnchorEditor? editor;
  final Color accent;

  _NoteLinks(this.page, this.traces, this.ink, this.editor, this.accent)
      : super(repaint: editor ?? ink.revision);

  @override
  void paint(Canvas canvas, Size size) {
    final visible = traces.where((t) => !ink.erased.contains(t.stroke) && editor?.isSelected(t) != true);
    final marked = <(Anchor, Anchor?)>{};
    for (final (stroke, bounds) in _noteBounds(visible)) {
      final line = page.lines.where((l) => l.contains(stroke.anchor)).firstOrNull;
      if (line?.paragraph == null) continue;
      final range = PageSelection.forNote(page, line!, stroke.anchor.offset, stroke.anchorEnd);
      if (marked.add((stroke.anchor, stroke.anchorEnd))) {
        paintAnchorMark(canvas, range, accent.withValues(alpha: .76));
      }
      paintNoteLink(canvas, page, range, bounds.inflate(5), accent.withValues(alpha: .48));
    }
  }

  @override
  bool shouldRepaint(_NoteLinks oldDelegate) => traces != oldDelegate.traces ||
      editor != oldDelegate.editor || accent != oldDelegate.accent;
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
          if (trace.highlightHeight case final height?) {
            final rect = Rect.fromCenter(center: trace.bounds.center,
                width: trace.bounds.width, height: height);
            canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(3)),
                Paint()..color = stroke.color.withValues(alpha: .4));
          } else {
            draw(trace.samples, stroke.color, stroke.width, stroke.marker);
          }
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
      !listEquals(traces, oldDelegate.traces) || editor != oldDelegate.editor || surface.night != oldDelegate.surface.night ||
      surface.hidden != oldDelegate.surface.hidden;
}
