import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_reader/anchor_editor.dart';
import 'package:ink_reader/epub.dart';
import 'package:ink_reader/ink.dart';
import 'package:ink_reader/layout.dart';
import 'package:ink_reader/library.dart';
import 'package:ink_reader/reader.dart';
import 'package:ink_reader/text_selection.dart';
import 'package:ink_reader/writing_surface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Book book;
  setUpAll(() async {
    final font = FontLoader('NotoSerifSC')
      ..addFont(rootBundle.load('assets/NotoSerifSC-Regular.otf'));
    await font.load();
    book = parseEpub(await File('assets/river.epub').readAsBytes());
  });

  ChapterLayout layout(Size size, {double font = 21, double spacing = 1.9}) {
    final layout = ChapterLayout(book.chapters.first, size, font, spacing, Colors.black);
    addTearDown(layout.dispose);
    return layout;
  }

  Sample sample(Offset p) => (point: p, pressure: .55);

  test('EPUB spine, title, local image and paragraph order', () {
    expect(book.title, '山水之间');
    expect(book.chapters.map((c) => c.title), ['江上初晴', '松间小径', '一盏新茶']);
    expect(book.chapters.first.blocks[1].aspect, closeTo(3, .01));
    expect(book.chapters.first.blocks[2].text, startsWith('天刚亮'));
  });

  test('a marked phrase follows the exact characters across lines and pages', () {
    final landscape = layout(const Size(1200, 540));
    final page = landscape.pages.first;
    final line = page.lines.firstWhere((l) => l.block == 2);
    final from = line.end - 11;
    final to = line.end;
    final a = line.glyphBox(from).centerLeft.translate(.1, 4);
    final b = line.glyphBox(to - 1).centerRight.translate(-.1, 4);
    final stroke = Stroke.capture(page, [sample(a), sample(b)], Colors.orange, 12, true, []);
    expect(stroke.anchor, (block: 2, offset: from));
    expect(stroke.rangeEnd, to);
    final saved = jsonDecode(jsonEncode(stroke));
    final restored = Stroke.fromJson(saved);
    var splitPages = false;
    for (final size in const [Size(754, 985), Size(360, 90), Size(220, 140), Size(1200, 540)]) {
      final resized = layout(size, font: 26, spacing: 2.25);
      final pages = resized.pages.where((p) => restored.project(p).isNotEmpty).toList();
      if (pages.length > 1) splitPages = true;
      expect(resized.pages[resized.pageAt(stroke.anchor)], pages.first);
      var cursor = from;
      for (final p in pages) {
        for (final trace in restored.project(p)) {
          final row = p.nearestLine(trace.bounds.center);
          expect(row.block, 2);
          expect(row.nearestGlyph(trace.bounds.left), cursor);
          cursor = row.nearestGlyph(trace.bounds.right) + 1;
        }
      }
      expect(cursor, to);
    }
    expect(splitPages, isTrue);
    final restoredLine = restored.project(page).single;
    expect((restoredLine.samples.first.point - a).distance, lessThan(.01));
    expect((restoredLine.samples.last.point - b).distance, lessThan(.01));
  });

  test('neighboring handwriting keeps its shape and eraser hits between samples', () {
    final page = layout(const Size(1200, 540)).pages.first;
    final line = page.lines.firstWhere((l) => l.block == 2);
    final center = line.glyphBox(28).center;
    final a = Stroke.capture(page, [
      sample(center.translate(-12, -6)), sample(center.translate(16, -6)),
    ], Colors.black, 2, false, []);
    final b = Stroke.capture(page, [
      sample(center.translate(12, -15)), sample(center.translate(12, 12)),
    ], Colors.black, 2, false, [a.project(page).single]);
    expect(b.anchor, a.anchor);
    expect(a.rangeEnd, isNull);
    expect(a.project(page).single.hit(center), isTrue);
    final portrait = layout(const Size(760, 900), font: 28);
    final traces = visibleInk([a, b], portrait.pages[portrait.pageAt(a.anchor)]);
    expect(traces, hasLength(2));
    expect(traces.last.bounds.height, closeTo(36, .01));
    expect(traces.last.bounds.left - traces.first.bounds.left, closeTo(32, .01));
  });

  test('a loop around text stays closed on each wrapped line', () {
    final page = layout(const Size(1200, 540)).pages.first;
    final line = page.lines.firstWhere((row) => row.block == 2);
    final first = line.glyphBox(18).center;
    final last = line.glyphBox(32).center;
    final middle = Offset.lerp(first, last, .5)!;
    final loop = Stroke.capture(page, [
      sample(first), sample(middle.translate(0, -15)), sample(last),
      sample(middle.translate(0, 15)), sample(first),
    ], Colors.blue, 2, false, []);
    final resized = layout(const Size(380, 680));
    final parts = resized.pages.expand(loop.project).toList();
    expect(parts.length, greaterThan(1));
    for (final part in parts) {
      expect(part.samples.first, part.samples.last);
      expect(part.bounds.height, closeTo(30, .01));
    }
  });

  test('nearby pen strokes share a character without joining the next one', () {
    final page = layout(const Size(1200, 540)).pages.first;
    final line = page.lines.firstWhere((l) => l.block == 2);
    final center = line.glyphBox(9).center;
    final strokes = <Stroke>[];
    void add(Offset a, Offset b) {
      strokes.add(Stroke.capture(page, [sample(a), sample(b)], Colors.black, 2, false,
          visibleInk(strokes, page)));
    }
    add(center.translate(-10, 0), center.translate(10, 0));
    add(center.translate(0, -9), center.translate(0, 9));
    add(center.translate(14, 0), center.translate(32, 0));
    expect(strokes[1].groupKey, strokes.first.groupKey);
    expect(strokes.last.anchor, isNot(strokes.first.anchor));
    expect(strokes.last.groupKey, isNot(strokes.first.groupKey));
  });

  test('rebasing stays in place, survives EPUB export and follows the new glyph after wrapping', () async {
    final dir = await Directory.systemTemp.createTemp('yejian-anchor-');
    addTearDown(() => dir.delete(recursive: true));
    final reading = await Library(dir).read(id: Library.sampleId);
    final page = layout(const Size(1200, 540)).pages.first;
    final line = page.lines.firstWhere((l) => l.block == 2);
    final point = line.glyphBox(17).center.translate(0, 8);
    final mark = Stroke.capture(page, [sample(point)], Colors.blue, 2, false, []);
    final trace = mark.project(page).single;
    final edited = trace.reanchor(page, line, 15, 0, 42);
    expect((edited.project(page).single.samples.single.point - point).distance, lessThan(.01));
    reading.notes[0] = [edited];
    await reading.saveInk();
    final bytes = await (await reading.exportCopy()).readAsBytes();
    final other = Library(await Directory('${dir.path}/other').create());
    final restored = (await other.read(importedBytes: bytes)).notes[0]!.single;
    expect(restored.groupKey, edited.groupKey);
    expect(restored.anchor, (block: 2, offset: 15));
    final narrow = layout(const Size(380, 680), font: 24, spacing: 2.25);
    final target = narrow.pages[narrow.pageAt(restored.anchor)];
    final row = target.lines.firstWhere((l) => l.contains(restored.anchor));
    expect(row.start, greaterThan(line.start));
    final expected = row.glyphBox(15).center + (point - line.glyphBox(15).center) * (row.unit / line.unit);
    final projected = visibleInk([restored], target).single.samples.single;
    expect((projected.point - expected).distance, lessThan(.01));
    expect(projected.pressure, .55);
  });

  test('note grips resize across lines without stretching or duplicating the ink', () {
    final page = layout(const Size(380, 900)).pages.first;
    final lines = page.lines.where((l) => l.block == 2).toList();
    final first = lines.first, next = lines[1];
    final editor = AnchorEditor();
    addTearDown(editor.dispose);
    var strokes = [
      for (final dx in [0.0, .8])
        Stroke((block: 2, offset: 4), null, Colors.green, 3, false,
            [sample(Offset(dx, 2))], group: 8, background: NoteBackground.paper),
    ];
    final initial = visibleInk(strokes, page);
    editor.selectGroup(page, initial, strokes.first);
    void resize(Offset handle, Offset to) {
      final traces = visibleInk(strokes, page);
      editor.sync({page: traces});
      editor.start(page, handle);
      strokes = editor.finish(to, traces, strokes)!;
      final after = visibleInk(strokes, page);
      expect(after, hasLength(2));
      for (final (i, trace) in after.indexed) {
        expect((trace.bounds.center - initial[i].bounds.center).distance, lessThan(.01));
        expect(trace.stroke.rangeEnd, isNull);
        expect(trace.stroke.background, NoteBackground.paper);
        expect(trace.stroke.groupKey, strokes.first.groupKey);
      }
    }
    final glyph = first.glyphBox(4);
    final dy = first.unit * .59 + 7;
    resize(Offset(glyph.right, glyph.center.dy + dy), next.glyphBox(next.start + 2).center);
    final end = (block: 2, offset: next.start + 2);
    expect(strokes.every((s) => s.anchorEnd == end), isTrue);
    resize(Offset(glyph.left, glyph.center.dy - dy), first.glyphBox(2).center);
    expect(strokes.first.anchor.offset, 2);
    expect(strokes.last.anchorEnd, end);
    final last = next.glyphBox(end.offset);
    resize(Offset(last.right, last.center.dy + dy), first.glyphBox(2).center);
    expect(strokes.every((s) => s.anchorEnd == null), isTrue);
  });

  test('notes merge within 24 logical pixels of the nearest ink bounds', () {
    final page = layout(const Size(1200, 540)).pages.first;
    final editor = AnchorEditor();
    addTearDown(editor.dispose);
    final strokes = [
      for (final id in [1, 2, 3])
        Stroke((block: 2, offset: id + 2), null, Colors.green, 4, false,
            [sample(Offset.zero)], group: id, background: id == 1 ? NoteBackground.yellow : null),
    ];
    const start = Offset(300, 180);
    final traces = [
      Trace(strokes[0], [sample(start)]),
      Trace(strokes[1], [sample(const Offset(500, 180))]),
      Trace(strokes[2], [sample(const Offset(540, 180))]),
    ];
    editor.selectGroup(page, traces, strokes.first);
    editor.start(page, start);
    void preview(double x, double y, Stroke? expected) {
      editor.move(Offset(x, y), traces);
      expect(editor.mergeTarget.value, expected);
    }
    // The two 4dp strokes each extend 2dp past their centre.
    preview(471, 180, null);
    preview(472, 180, strokes[1]);
    preview(478, 158, null);
    preview(480, 160, strokes[1]);
    preview(526, 180, strokes[2]);
    preview(465, 180, null);
    final merged = editor.finish(const Offset(526, 180), traces, strokes)!;
    expect(merged.first.groupKey, strokes[2].groupKey);
    expect(merged.first.background, NoteBackground.yellow);
    expect(merged.last.background, NoteBackground.yellow);
    expect(merged[1], same(strokes[1]));
    expect(editor.mergeTarget.value, isNull);
  });

  test('cross-page drops keep the group inside the page and merge only with the destination', () {
    final pages = layout(const Size(380, 540)).pages;
    final left = pages.first, right = pages[1];
    final editor = AnchorEditor();
    addTearDown(editor.dispose);
    final a = left.lines.firstWhere((line) => line.paragraph != null);
    final b = right.lines.firstWhere((line) => line.paragraph != null);
    Stroke note(BookLine line, int id) => Stroke((block: line.block, offset: line.start),
        null, Colors.green, 3, false, [sample(Offset.zero)], group: id);
    final strokes = [note(a, 1), note(b, 2)];
    const start = Offset(180, 330);
    final from = [Trace(strokes.first, [sample(start), sample(start.translate(90, 0))])];
    final to = [Trace(strokes.last, [sample(const Offset(210, 330))])];
    editor.setPages({left: from, right: to});
    editor.selectGroup(left, from, strokes.first);
    editor.start(left, start);
    final snapped = editor.finish(const Offset(350, 330), from, strokes)!;
    final shown = visibleInk(snapped, right, facing: left).first;
    expect(shown.stroke.opposite, isTrue);
    expect(shown.stroke.anchor, strokes.first.anchor);
    expect(shown.bounds.left, greaterThanOrEqualTo(0));
    expect(shown.bounds.width, closeTo(90, .01));
    editor.selectGroup(left, from, strokes.first);
    editor.start(left, start);
    const target = Offset(522, 330);
    editor.move(target, from);
    expect(editor.mergeTarget.value, strokes.last);
    final merged = editor.finish(target, from, strokes)!;
    expect(merged.map((s) => s.groupKey), everyElement(strokes.last.groupKey));
    expect(merged.map((s) => s.opposite), everyElement(isFalse));
    expect(visibleInk(merged, right, facing: left), hasLength(2));
  });

  test('whole notes preview the largest overlap and merge at the destination anchor', () {
    final page = layout(const Size(1200, 540)).pages.first;
    final line = page.lines.firstWhere((l) => l.block == 2);
    Stroke note(int glyph, int group, double shift) => Stroke(
        (block: 2, offset: glyph), null, Colors.green, 3, false,
        [sample(Offset(shift, 0)), sample(Offset(shift + 1, 1))], group: group,
        background: group == 2 ? NoteBackground.sketch : NoteBackground.floating,
        anchorEnd: group == 2 ? (block: 2, offset: 17) : null);
    final strokes = [note(3, 1, 0), note(3, 1, 1), note(12, 2, 0),
        note(12, 2, 1), note(12, 3, 1.6)];
    final traces = visibleInk(strokes, page);
    final editor = AnchorEditor();
    addTearDown(editor.dispose);
    final start = line.glyphBox(3).center;
    final end = line.glyphBox(12).center;
    editor.selectGroup(page, traces, strokes.first);
    editor.start(page, start);
    editor.move(end, traces);
    expect(editor.mergeTarget.value, strokes[2]);
    editor.move(start.translate(60, 0), traces);
    expect(editor.mergeTarget.value, isNull);
    final merged = editor.finish(end, traces, strokes)!;
    expect(editor.mergeTarget.value, isNull);
    expect(merged.take(4).every((s) => s.groupKey == strokes[2].groupKey), isTrue);
    expect(merged.take(4).map((s) => s.background), everyElement(NoteBackground.sketch));
    expect(merged.take(4).every((s) => s.anchorEnd == (block: 2, offset: 17)), isTrue);
    expect(merged.last, same(strokes.last));
    final restored = visibleInk([for (final s in merged) Stroke.fromJson(jsonDecode(jsonEncode(s)))], page);
    for (final (i, trace) in restored.indexed) {
      final expected = traces[i].bounds.center + (i < 2 ? end - start : Offset.zero);
      expect((trace.bounds.center - expected).distance, lessThan(.01));
    }

    editor.selectGroup(page, traces, strokes.first);
    final second = traces[1].bounds.center;
    editor.start(page, second);
    editor.finish(second, traces, strokes);
    editor.start(page, start);
    editor.move(end, traces);
    expect(editor.mergeTarget.value, isNull);
    final partial = editor.finish(end, traces, strokes)!;
    expect(partial.first.groupKey, strokes.first.groupKey);
    expect(partial[2], same(strokes[2]));
  });

  test('moving a note keeps it on the page and its new offset survives export and reflow', () async {
    final dir = await Directory.systemTemp.createTemp('yejian-move-');
    addTearDown(() => dir.delete(recursive: true));
    final reading = await Library(dir).read(id: Library.sampleId);
    final page = layout(const Size(1200, 540)).pages.first;
    final row = page.lines.firstWhere((l) => l.block == 2);
    final start = row.glyphBox(15).center;
    final strokes = [
      for (final dx in [0.0, 32.0])
        Stroke((block: 2, offset: 15), null, Colors.green, 3, false,
            [sample(Offset(dx / row.unit, 0))], group: 12, anchorEnd: (block: 2, offset: 21)),
    ];
    final traces = visibleInk(strokes, page);
    final editor = AnchorEditor();
    addTearDown(editor.dispose);
    editor.selectGroup(page, traces, strokes.first);
    editor.start(page, start);
    final edge = editor.finish(const Offset(-100, -100), traces, strokes)!;
    final atEdge = visibleInk(edge, page);
    expect(atEdge.first.bounds.left, inInclusiveRange(1.5, 4));
    expect(atEdge.first.bounds.top, inInclusiveRange(1.5, 4));
    expect(edge.first.margin, -1);
    expect(atEdge.last.bounds.left - atEdge.first.bounds.left, closeTo(32, .01));
    final destination = start.translate(22, 11);
    editor.sync({page: atEdge});
    editor.start(page, atEdge.first.bounds.center);
    final moved = editor.finish(destination, atEdge, edge)!;
    expect(moved.first.groupKey, strokes.first.groupKey);
    expect(moved.last.groupKey, strokes.last.groupKey);
    expect(moved.every((s) => s.anchorEnd == (block: 2, offset: 21)), isTrue);
    reading.notes[0] = moved;
    await reading.saveInk();
    final bytes = await (await reading.exportCopy()).readAsBytes();
    final other = Library(await Directory('${dir.path}/other').create());
    final restored = (await other.read(importedBytes: bytes)).notes[0]!;
    expect(jsonEncode(restored), jsonEncode(moved));
    final narrow = layout(const Size(380, 680), font: 24);
    final target = narrow.pages[narrow.pageAt(strokes.first.anchor)];
    final line = target.lines.firstWhere((l) => l.contains(strokes.first.anchor));
    for (final (i, trace) in visibleInk(restored, target).indexed) {
      final offset = Offset(22.0 + 32 * i, 11) * (line.unit / row.unit);
      expect((trace.bounds.center - line.glyphBox(15).center - offset).distance, lessThan(.01));
    }
  });

  test('an ink point on an illustration follows image scale and position', () {
    final original = layout(const Size(1200, 540)).pages.first;
    final image = original.lines.firstWhere((l) => l.block == 1);
    Offset spot(BookLine l) => l.box.topLeft + Offset(l.box.width * .3, l.box.height * .7);
    final dot = Stroke.capture(original, [sample(spot(image))], Colors.red, 2, false, []);
    final rotated = layout(const Size(750, 960), font: 27).pages.first;
    final expected = spot(rotated.lines.firstWhere((l) => l.block == 1));
    expect((dot.project(rotated).single.bounds.center - expected).distance, lessThan(.01));
  });

  test('legacy margin notes can be rebound while images, markers and ranges stay read-only', () {
    final page = layout(const Size(1200, 540)).pages.first;
    final line = page.lines.firstWhere((l) => l.block == 2);
    final image = page.lines.firstWhere((l) => l.paragraph == null);
    final old = Stroke((block: 2, offset: 2), null, Colors.blue, 2, false,
        [sample(const Offset(-1, 0))], margin: -1);
    final strokes = [
      Stroke.fromJson(jsonDecode(jsonEncode(old))),
      Stroke.capture(page, [sample(image.box.center)], Colors.black, 2, false, []),
      Stroke.capture(page, [sample(line.glyphBox(5).center)], Colors.yellow, 12, true, []),
      Stroke.capture(page, [sample(line.glyphBox(7).center), sample(line.glyphBox(12).center)],
          Colors.black, 2, false, []),
    ];
    final traces = visibleInk(strokes, page);
    final editor = AnchorEditor();
    addTearDown(editor.dispose);
    final target = line.glyphBox(14).center;
    for (final trace in traces.skip(1)) {
      final point = trace.samples.first.point;
      editor.start(page, point);
      expect(editor.finish(point, traces, strokes), isNull);
      editor.start(page, point);
      expect(editor.finish(target, traces, strokes), isNull);
    }
    final point = traces.first.bounds.center;
    editor.start(page, point);
    editor.finish(point, traces, strokes);
    editor.start(page, line.glyphBox(2).bottomCenter);
    expect(editor.finish(image.box.center, traces, strokes), isNull);
    editor.start(page, line.glyphBox(2).bottomCenter);
    final changed = editor.finish(target, traces, strokes)!;
    expect(changed.first.anchor, (block: 2, offset: 14));
    expect(changed.first.margin, -1);
    expect(visibleInk(changed, page).first.bounds.center, point);
    expect(changed.skip(1), strokes.skip(1));
  });

  test('a margin check mark follows its word vertically but stays outside the text', () {
    final page = layout(const Size(1200, 540)).pages.first;
    final line = page.lines.firstWhere((l) => l.block == 2);
    final start = Offset(page.rightEdge + 12, line.box.center.dy);
    final mark = Stroke.capture(page, [
      sample(start), sample(start.translate(9, 10)), sample(start.translate(25, -10)),
    ], Colors.blue, 2, false, []);
    final copy = Stroke.fromJson(jsonDecode(jsonEncode(mark)));
    final rotated = layout(const Size(754, 985));
    final target = rotated.pages[rotated.pageAt(copy.anchor)];
    final row = target.lines.singleWhere((l) => l.contains(copy.anchor));
    final trace = visibleInk([copy], target).single;
    expect(trace.bounds.left, greaterThanOrEqualTo(target.rightEdge));
    expect(trace.bounds.right, lessThanOrEqualTo(target.size.width));
    expect(trace.bounds.center.dy, closeTo(row.box.center.dy, 1));
  });

  test('position and ink survive an offline reopen and rapid consecutive saves', () async {
    final dir = await Directory.systemTemp.createTemp('yejian-test-');
    addTearDown(() => dir.delete(recursive: true));
    final library = Library(dir);
    final reading = await library.read(id: Library.sampleId);
    expect(reading.landscapeSpread, isTrue);
    expect(reading.serif, isTrue);
    expect(reading.barPosition, const Offset(.5, 1));
    reading.barPosition = const Offset(.42, .27);
    reading.serif = false;
    reading.landscapeSpread = false;
    reading.chapter = 1;
    reading.anchor = (block: 2, offset: 3);
    await reading.savePosition();
    final stroke = Stroke(reading.anchor, null, Colors.blue, 2, false, [sample(const Offset(1, 1))]);
    final writes = <Future<void>>[];
    for (var n = 1; n <= 3; n++) {
      reading.notes[1] = List.filled(n, stroke);
      writes.add(reading.saveInk());
    }
    await Future.wait(writes);
    final restored = await library.read(id: await library.lastBook());
    expect(restored.chapter, 1);
    expect(restored.serif, isFalse);
    expect(restored.barPosition, reading.barPosition);
    expect(restored.landscapeSpread, isFalse);
    expect(restored.anchor, reading.anchor);
    expect(restored.notes[1], hasLength(3));
    expect(restored.notes[1]!.first.points, stroke.points);
    expect((await library.shelf()).single.title, reading.book.title);
  });

  Future<_SpreadReading> openSpread(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 760);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final reading = _SpreadReading();
    await tester.pumpWidget(MaterialApp(home: Reader(reading)));
    return reading;
  }

  testWidgets('switching fonts rebuilds the page at the same anchor', (tester) async {
    final reading = await openSpread(tester);
    String? family() => tester.widget<WritingSurface>(find.byType(WritingSurface))
        .page.lines.first.fontFamily;
    final anchor = reading.anchor;
    expect(family(), 'NotoSerifSC');
    await tester.tap(find.byTooltip('阅读设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('黑体'));
    await tester.pumpAndSettle();
    expect(family(), isNull);
    expect(reading.anchor, anchor);
    await tester.tap(find.text('宋体'));
    await tester.pumpAndSettle();
    expect(family(), 'NotoSerifSC');
  });

  testWidgets('finger taps use thirds of the full reading area in both orientations', (tester) async {
    final reading = await openSpread(tester);
    for (final size in const [Size(1200, 760), Size(750, 1200)]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      final third = size.width / 3;
      Future<void> tap(double x) async {
        await tester.tapAt(Offset(x, size.height / 2));
        await tester.pumpAndSettle();
      }
      await tap(third);
      expect(find.byTooltip('阅读设置'), findsNothing);
      await tap(2 * third - 1);
      expect(find.byTooltip('阅读设置'), findsOneWidget);
      expect(reading.anchor, beginning);
      await tap(2 * third);
      expect(reading.anchor, isNot(beginning));
      await tap(third - 1);
      expect(reading.anchor, beginning);
      expect(find.byTooltip('阅读设置'), findsOneWidget);
    }
  });

  testWidgets('page turns do not postpone folding and center taps restore the bars for 2.5 seconds', (tester) async {
    final reading = await openSpread(tester);
    final header = find.byTooltip('阅读设置');
    final footer = find.byTooltip('下一页');
    final bubble = find.byTooltip('展开手写工具栏');
    await tester.pump(const Duration(milliseconds: 2499));
    await tester.tapAt(const Offset(1050, 360));
    await tester.pump();
    expect(reading.anchor, isNot(beginning));
    expect(header, findsOneWidget);
    expect(footer, findsOneWidget);
    final page = tester.widget<WritingSurface>(find.byType(WritingSurface)).page;
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pumpAndSettle();
    expect(header, findsNothing);
    expect(footer, findsNothing);
    expect(bubble, findsOneWidget);
    await tester.tapAt(const Offset(600, 350));
    await tester.pumpAndSettle();
    expect(header, findsOneWidget);
    expect(footer, findsOneWidget);
    expect(bubble, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 2500));
    await tester.pumpAndSettle();
    expect(header, findsNothing);
    expect(footer, findsNothing);
    expect(tester.widget<WritingSurface>(find.byType(WritingSurface)).page, same(page));
  });

  testWidgets('revealing the header does not restart the pen timer', (tester) async {
    await openSpread(tester);
    await tester.pump(const Duration(milliseconds: 2500));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('展开手写工具栏'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 1200));
    await tester.tapAt(const Offset(600, 350));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 1300));
    await tester.pumpAndSettle();
    expect(find.byTooltip('展开手写工具栏'), findsOneWidget);
    expect(find.byTooltip('阅读设置'), findsOneWidget);
  });

  testWidgets('manual collapse leaves the reading controls and active tool intact', (tester) async {
    final reading = await openSpread(tester);
    final collapse = find.byTooltip('收起手写工具栏');
    final expand = find.byTooltip('展开手写工具栏');
    await tester.tap(find.byTooltip('锚点'));
    await tester.pumpAndSettle();
    await tester.tap(collapse);
    await tester.pumpAndSettle();
    expect(expand, findsOneWidget);
    expect(find.byTooltip('阅读设置'), findsOneWidget);
    expect(find.byTooltip('下一页'), findsOneWidget);
    await tester.tap(expand);
    await tester.pumpAndSettle();
    expect(collapse, findsOneWidget);
    expect(tester.widget<WritingSurface>(find.byType(WritingSurface)).tool, Tool.anchor);
    expect(reading.notes, isEmpty);
    expect(reading.anchor, beginning);
    await tester.pump(const Duration(milliseconds: 2500));
    await tester.pumpAndSettle();
    expect(expand, findsOneWidget);
  });

  testWidgets('idle toolbar folds after 2.5 seconds, moves and restores the active brush', (tester) async {
    final reading = await openSpread(tester);
    final grip = find.byTooltip('拖动工具栏');
    final bubble = find.byTooltip('展开手写工具栏');
    final surface = find.byType(WritingSurface);
    final page = tester.widget<WritingSurface>(surface).page;
    final initial = tester.getCenter(grip);
    const shift = Offset(112, -246);
    await tester.drag(grip, shift);
    await tester.pumpAndSettle();
    expect((tester.getCenter(grip) - initial - shift).distance, lessThan(.1));
    expect(reading.notes, isEmpty);
    await tester.pump(const Duration(milliseconds: 1500));
    await tester.tap(find.byTooltip('荧光笔'));
    await tester.pumpAndSettle();
    final brush = tester.widget<WritingSurface>(surface);
    expect(brush.tool, Tool.marker);
    await tester.pump(const Duration(milliseconds: 1200));
    expect(grip, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1300));
    await tester.pumpAndSettle();
    expect(tester.getSize(bubble), const Size.square(48));
    final before = tester.getCenter(bubble);
    final drag = await tester.startGesture(before, kind: PointerDeviceKind.stylus);
    await tester.pump(const Duration(milliseconds: 800));
    await drag.moveBy(const Offset(-180, 60));
    await tester.pump();
    await drag.up();
    await tester.pumpAndSettle();
    expect((tester.getCenter(bubble) - before - const Offset(-180, 60)).distance, lessThan(.1));
    await tester.tap(bubble);
    await tester.pumpAndSettle();
    expect(grip, findsOneWidget);
    final after = tester.widget<WritingSurface>(surface);
    expect(after.tool, brush.tool);
    expect(after.color, brush.color);
    expect(after.width, brush.width);
    expect(after.page, same(page));
    expect(reading.notes, isEmpty);
    expect(reading.anchor, beginning);
  });

  testWidgets('narrow toolbar follows the pointer and stays inside after rotation', (tester) async {
    final reading = await openSpread(tester);
    tester.view.physicalSize = const Size(390, 820);
    await tester.pumpAndSettle();
    final grip = find.byTooltip('拖动工具栏');
    final before = tester.getCenter(grip);
    await tester.drag(grip, const Offset(0, -220));
    await tester.pumpAndSettle();
    expect(tester.getCenter(grip).dy, closeTo(before.dy - 220, .1));
    await tester.drag(grip, const Offset(-1000, -1000));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(820, 390);
    await tester.pumpAndSettle();
    expect(tester.getRect(grip).top, greaterThanOrEqualTo(76));
    expect(tester.getRect(grip).left, greaterThanOrEqualTo(10));
    expect(tester.getRect(find.byTooltip('重做')).right, lessThanOrEqualTo(810));
    expect(reading.notes, isEmpty);
  });

  testWidgets('pen contact postpones folding, undo survives expansion', (tester) async {
    final reading = await openSpread(tester);
    final grip = find.byTooltip('拖动工具栏');
    await tester.pump(const Duration(seconds: 1));
    await tester.tapAt(const Offset(1050, 360));
    await tester.pumpAndSettle();
    expect(reading.anchor, isNot(beginning));
    await tester.pump(const Duration(seconds: 1));
    expect(grip, findsOneWidget);
    final pen = await tester.startGesture(const Offset(280, 360), kind: PointerDeviceKind.stylus);
    await tester.pump(const Duration(seconds: 6));
    expect(grip, findsOneWidget);
    await pen.up();
    await tester.pumpAndSettle();
    expect(reading.notes[reading.chapter], hasLength(1));
    await tester.pump(const Duration(milliseconds: 2500));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('展开手写工具栏'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('撤销'));
    await tester.pumpAndSettle();
    expect(reading.notes[reading.chapter], isEmpty);
  });

  testWidgets('floating controls keep the same pages and ink coordinates in both orientations',
      (tester) async {
    final reading = await openSpread(tester);
    for (final size in const [Size(1200, 760), Size(750, 1200)]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      final surface = find.byType(WritingSurface);
      final before = tester.widget<WritingSurface>(surface);
      final anchor = reading.anchor;
      final printed = find.byType(PrintedPage);
      final rect = tester.getRect(printed.first);
      Future<void> toggle(Offset point) async {
        await tester.tapAt(point);
        await tester.pumpAndSettle();
        final after = tester.widget<WritingSurface>(surface);
        expect(after.page, same(before.page));
        expect(after.rightPage, same(before.rightPage));
        expect(tester.getRect(printed.first), rect);
        expect(tester.getRect(surface), Offset.zero & size);
        expect(reading.anchor, anchor);
      }
      await toggle(size.center(Offset.zero));
      expect(find.byTooltip('阅读设置'), findsNothing);
      await toggle(size.center(Offset.zero));
      expect(find.byTooltip('钢笔'), findsOneWidget);
      await toggle(tester.getCenter(find.byTooltip('隐藏批注')));
      expect(find.byTooltip('钢笔'), findsNothing);
      await toggle(tester.getCenter(find.byTooltip('显示批注')));
      expect(find.byTooltip('钢笔'), findsOneWidget);
    }
  });

  testWidgets('floating controls intercept taps and pen input over the page', (tester) async {
    final reading = await openSpread(tester);
    const bars = [Offset(500, 28), Offset(500, 740)];
    for (final point in bars) {
      await tester.tapAt(point);
      await tester.pumpAndSettle();
      expect(find.byTooltip('阅读设置'), findsOneWidget);
    }
    for (final point in [...bars, tester.getCenter(find.byTooltip('钢笔'))]) {
      await tester.tapAt(point, kind: PointerDeviceKind.stylus);
      await tester.pumpAndSettle();
    }
    expect(reading.notes, isEmpty);
    expect(reading.anchor, beginning);
  });

  testWidgets('spread turns by two and keeps an odd last page on the left across chapter changes',
      (tester) async {
    final reading = await openSpread(tester);
    final printed = find.byType(PrintedPage);
    expect(printed, findsNWidgets(2));
    final left = tester.getRect(printed.first);
    expect(find.text('1–2  /  3'), findsOneWidget);
    await tester.tapAt(const Offset(600, 390));
    await tester.pumpAndSettle();
    expect(find.byTooltip('阅读设置'), findsNothing);
    await tester.tapAt(const Offset(600, 390));
    await tester.pumpAndSettle();
    expect(find.byTooltip('阅读设置'), findsOneWidget);
    await tester.dragFrom(const Offset(950, 360), const Offset(-560, 0));
    await tester.pumpAndSettle();
    expect(printed, findsOneWidget);
    expect(find.text('3  /  3'), findsOneWidget);
    expect(tester.getRect(printed), left);
    expect(find.byType(VerticalDivider), findsOneWidget);
    final last = reading.anchor;
    await tester.tapAt(const Offset(1100, 390));
    await tester.pumpAndSettle();
    expect(reading.chapter, 1);
    expect(find.text('1–2  /  2'), findsOneWidget);
    final next = find.widgetWithIcon(IconButton, Icons.chevron_right_rounded);
    expect(tester.widget<IconButton>(next).onPressed, isNull);
    await tester.tapAt(const Offset(70, 390));
    await tester.pumpAndSettle();
    expect(reading.chapter, 0);
    expect(reading.anchor, last);
    expect(tester.getRect(printed), left);
    await tester.tap(find.byTooltip('上一页'));
    await tester.pumpAndSettle();
    expect(reading.anchor, beginning);
    expect(printed, findsNWidgets(2));
  });

  testWidgets('odd last page aligns ink with the text and ignores the pen on the blank right page',
      (tester) async {
    final reading = await openSpread(tester);
    await tester.tap(find.byTooltip('下一页'));
    await tester.pumpAndSettle();
    final printed = find.byType(PrintedPage);
    final page = tester.widget<PrintedPage>(printed).page;
    final ink = find.descendant(of: find.byType(WritingSurface), matching: find.byType(ClipRect));
    expect(tester.getRect(ink), tester.getRect(printed));
    await tester.tapAt(const Offset(750, 390), kind: PointerDeviceKind.stylus);
    await tester.pumpAndSettle();
    expect(reading.notes, isEmpty);
    final point = page.lines[1].glyphBox(2).center;
    await tester.tapAt(tester.getTopLeft(printed) + point, kind: PointerDeviceKind.stylus);
    await tester.pumpAndSettle();
    final mark = reading.notes[0]!.single;
    expect((mark.project(page).single.samples.first.point - point).distance, lessThan(.01));
  });

  testWidgets('right-side ink uses local coordinates, survives rotation and rejects the other palm',
      (tester) async {
    final reading = await openSpread(tester);
    final printed = find.byType(PrintedPage);
    final right = tester.widget<PrintedPage>(printed.last).page;
    final center = right.lines[4].glyphBox(2).center;
    final global = tester.getTopLeft(printed.last) + center;
    await tester.tapAt(const Offset(600, 390), kind: PointerDeviceKind.stylus);
    await tester.pumpAndSettle();
    expect(reading.notes, isEmpty);
    final palm = await tester.startGesture(const Offset(450, 370), pointer: 10);
    final pen = await tester.startGesture(global, pointer: 11, kind: PointerDeviceKind.stylus);
    await pen.moveBy(const Offset(14, 3));
    await palm.moveBy(const Offset(-180, 0));
    await palm.up();
    await pen.up();
    await tester.pumpAndSettle();
    final mark = reading.notes[0]!.single;
    expect(reading.anchor, mark.anchor);
    expect(mark.anchor.block, right.lines[4].block);
    expect(mark.project(tester.widget<PrintedPage>(printed.first).page), isEmpty);
    expect((mark.project(right).single.samples.first.point - center).distance, lessThan(.01));
    await tester.tap(find.byTooltip('撤销'));
    await tester.pumpAndSettle();
    expect(reading.notes[0], isEmpty);
    await tester.tap(find.byTooltip('重做'));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(760, 1200);
    await tester.pumpAndSettle();
    expect(printed, findsOneWidget);
    expect(mark.project(tester.widget<PrintedPage>(printed).page), isNotEmpty);
    tester.view.physicalSize = const Size(1200, 760);
    await tester.pumpAndSettle();
    expect(mark.project(tester.widget<PrintedPage>(printed.last).page), isNotEmpty);
    await tester.tapAt(global, kind: PointerDeviceKind.invertedStylus);
    await tester.pumpAndSettle();
    expect(reading.notes[0], isEmpty);
  });

  testWidgets('dragging a right-page anchor previews, saves a whole character and supports undo',
      (tester) async {
    final reading = await openSpread(tester);
    final printed = find.byType(PrintedPage).last;
    final page = tester.widget<PrintedPage>(printed).page;
    final origin = tester.getTopLeft(printed);
    final glyph = page.lines[3].glyphBox(2).shift(origin);
    const pen = PointerDeviceKind.stylus;
    final a = glyph.center.translate(-5, 0), b = glyph.center.translate(160, 0);
    await tester.tapAt(a, kind: pen);
    await tester.pumpAndSettle();
    await tester.tapAt(b, kind: pen);
    await tester.pumpAndSettle();
    final before = reading.notes[0]!;
    expect(before.last.groupKey, before.first.groupKey);
    await tester.pump(const Duration(seconds: 2));
    expect(find.byType(AnchorHint), findsOneWidget);
    await tester.tap(find.byTooltip('锚点'), kind: pen);
    await tester.pumpAndSettle();
    expect(find.byType(AnchorHint), findsNothing);
    await tester.tapAt(b);
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byTooltip('纸张同色'), findsOneWidget);
    await tester.tapAt(b);
    await tester.pump();
    expect(find.byTooltip('纸张同色'), findsOneWidget);
    final dest = page.lines[4];
    final drag = await tester.startGesture(glyph.bottomCenter);
    await drag.moveTo(origin + dest.glyphBox(3).center);
    await tester.pump();
    expect(reading.notes[0], same(before));
    await drag.up();
    await tester.pumpAndSettle();
    final after = reading.notes[0]!;
    expect(after.first.anchor, (block: dest.block, offset: 3));
    expect(after.last.groupKey, after.first.groupKey);
    expect(reading.anchor, after.first.anchor);
    for (final (i, trace) in visibleInk(after, page).indexed) {
      expect((origin + trace.bounds.center - [a, b][i]).distance, lessThan(.01));
    }
    tester.view.physicalSize = const Size(760, 1200);
    await tester.pumpAndSettle();
    final portrait = tester.widget<PrintedPage>(find.byType(PrintedPage)).page;
    expect(visibleInk(after, portrait), hasLength(2));
    expect(find.byType(VerticalDivider), findsNothing);
    final row = portrait.lines.firstWhere((l) => l.contains(after.first.anchor));
    final top = tester.getTopLeft(find.byType(PrintedPage));
    final again = await tester.startGesture(top + row.glyphBox(3).bottomCenter);
    await again.moveTo(top + row.glyphBox(2).center);
    await again.up();
    await tester.pumpAndSettle();
    expect(reading.notes[0]!.first.anchor, (block: row.block, offset: 2));
    await tester.tap(find.byTooltip('撤销'));
    await tester.pumpAndSettle();
    expect(reading.notes[0], same(after));
    await tester.tap(find.byTooltip('撤销'));
    await tester.pumpAndSettle();
    expect(reading.notes[0], same(before));
    await tester.tap(find.byTooltip('重做'));
    await tester.pumpAndSettle();
    expect(reading.notes[0], same(after));
  });

  testWidgets('note backgrounds toggle, move, undo and extend with the right-page group', (tester) async {
    final reading = await openSpread(tester);
    final printed = find.byType(PrintedPage).last;
    final page = tester.widget<PrintedPage>(printed).page;
    final origin = tester.getTopLeft(printed);
    final a = origin + page.lines[3].glyphBox(2).center;
    final b = a.translate(120, 0);
    const pen = PointerDeviceKind.stylus;
    await tester.tapAt(a, kind: pen);
    await tester.tapAt(b, kind: pen);
    await tester.pump(const Duration(milliseconds: 250));
    for (var i = 0; i < 2; i++) {
      await tester.tapAt(b);
      await tester.pump(const Duration(milliseconds: 100));
    }
    final key = reading.notes[0]!.first.groupKey;
    const names = ['纸张同色', '淡黄便签', '悬浮纸片', '手绘边缘'];
    Future<void> choose(String name) async {
      final button = find.byTooltip(name);
      expect(tester.getRect(printed).contains(tester.getCenter(button)), isTrue);
      await tester.tap(button);
      await tester.pump();
      expect(reading.notes[0], hasLength(2));
      expect(reading.notes[0]!.map((s) => s.groupKey), everyElement(key));
    }
    await tester.tap(find.byTooltip(names.first), kind: pen);
    await tester.pump();
    expect(reading.notes[0]!.first.background, isNull);
    for (final style in NoteBackground.values) {
      await choose(names[style.index]);
      expect(reading.notes[0]!.map((s) => s.background), everyElement(style));
    }
    await choose(names.last);
    expect(reading.notes[0]!.map((s) => s.background), everyElement(isNull));
    await choose(names[1]);
    final before = reading.notes[0]!;
    final drag = await tester.startGesture(b);
    const delta = Offset(40, 70);
    await drag.moveBy(delta);
    await tester.pump();
    expect(find.byTooltip(names.first), findsNothing);
    await drag.up();
    await tester.pump();
    final moved = reading.notes[0]!;
    expect(moved.map((s) => s.background), everyElement(NoteBackground.yellow));
    expect((visibleInk(moved, page).first.bounds.center + origin - a - delta).distance, lessThan(.01));
    await tester.tapAt(b.translate(130, 180));
    await tester.pump();
    expect(find.byTooltip(names.first), findsNothing);
    await tester.tap(find.byTooltip('撤销'));
    await tester.pump();
    expect(reading.notes[0], same(before));
    await tester.tap(find.byTooltip('撤销'));
    await tester.pump();
    expect(reading.notes[0]!.first.background, isNull);
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.byTooltip('重做'));
      await tester.pump();
    }
    for (final x in [18.0, 38.0]) {
      await tester.tapAt(b + delta + Offset(x, 0), kind: pen);
      await tester.pump();
    }
    expect(reading.notes[0], hasLength(4));
    expect(reading.notes[0]!.map((s) => s.background), everyElement(NoteBackground.yellow));
  });

  for (final fromRight in [false, true]) {
    testWidgets('move a note across the spread and back, fromRight=$fromRight', (tester) async {
      final reading = await openSpread(tester);
      final printed = find.byType(PrintedPage);
      final from = fromRight ? printed.last : printed.first;
      final to = fromRight ? printed.first : printed.last;
      final source = tester.widget<PrintedPage>(from).page;
      final destination = tester.widget<PrintedPage>(to).page;
      final origin = tester.getTopLeft(from);
      final other = tester.getTopLeft(to);
      final a = origin + source.lines[3].glyphBox(2).center;
      final b = a.translate(110, 0);
      final end = other + const Offset(290, 350);
      for (final point in [a, b]) {
        await tester.tapAt(point, kind: PointerDeviceKind.stylus);
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 250));
      Future<void> select(Offset point) async {
        await tester.tapAt(point);
        await tester.pump(const Duration(milliseconds: 80));
        await tester.tapAt(point);
        await tester.pump();
        expect(find.byTooltip('淡黄便签'), findsOneWidget);
      }
      Future<void> move(Offset point, Offset target) async {
        final drag = await tester.startGesture(point);
        await drag.moveTo(Offset(600, target.dy));
        await tester.pump();
        await drag.moveTo(target);
        await tester.pump();
        await drag.up();
        await tester.pumpAndSettle();
      }
      await select(b);
      await tester.tap(find.byTooltip('淡黄便签'));
      await tester.pump();
      final before = reading.notes[0]!;
      await move(b, end);
      final moved = reading.notes[0]!;
      expect(moved.map((s) => s.opposite), everyElement(isTrue));
      expect(moved.map((s) => s.groupKey), everyElement(before.first.groupKey));
      expect(moved.map((s) => s.background), everyElement(NoteBackground.yellow));
      expect(visibleInk(moved, source, facing: destination), isEmpty);
      final shown = visibleInk(moved, destination, facing: source);
      expect(shown, hasLength(2));
      expect((shown.last.bounds.center + other - end).distance, lessThan(.01));
      expect(tester.getRect(to).contains(tester.getCenter(find.byTooltip('淡黄便签'))), isTrue);
      await tester.tap(find.byTooltip('撤销'));
      await tester.pumpAndSettle();
      expect(reading.notes[0], same(before));
      await tester.tap(find.byTooltip('重做'));
      await tester.pumpAndSettle();
      expect(reading.notes[0], same(moved));
      tester.view.physicalSize = const Size(760, 1200);
      await tester.pumpAndSettle();
      final single = tester.widget<PrintedPage>(printed).page;
      expect(visibleInk(moved, single), hasLength(2));
      tester.view.physicalSize = const Size(1200, 760);
      await tester.pumpAndSettle();
      for (final dx in [14.0, 26.0]) {
        await tester.tapAt(end.translate(dx, 0), kind: PointerDeviceKind.stylus);
        await tester.pump();
      }
      final extended = reading.notes[0]!;
      expect(extended, hasLength(4));
      expect(extended.map((s) => s.groupKey), everyElement(before.first.groupKey));
      expect(extended.map((s) => s.opposite), everyElement(isTrue));
      expect(extended.map((s) => s.background), everyElement(NoteBackground.yellow));
      await tester.pump(const Duration(milliseconds: 250));
      await select(end);
      await move(end, b);
      final back = reading.notes[0]!;
      expect(back.map((s) => s.opposite), everyElement(isFalse));
      final restored = tester.widget<PrintedPage>(from).page;
      expect((visibleInk(back, restored)[1].bounds.center + origin - b).distance, lessThan(.01));
    });
  }

  testWidgets('double tap moves the whole right-page group without adding ink or undo steps', (tester) async {
    final reading = await openSpread(tester);
    final printed = find.byType(PrintedPage).last;
    final page = tester.widget<PrintedPage>(printed).page;
    final origin = tester.getTopLeft(printed);
    final a = origin + page.lines[3].glyphBox(2).center;
    final b = a.translate(120, 0);
    const pen = PointerDeviceKind.stylus;
    await tester.tapAt(a, kind: pen);
    await tester.tapAt(b, kind: pen);
    await tester.pump(const Duration(milliseconds: 250));
    for (var i = 0; i < 2; i++) {
      await tester.tapAt(b);
      await tester.pump(const Duration(milliseconds: 100));
    }
    final before = reading.notes[0]!;
    expect(before, hasLength(2));
    expect(tester.widget<WritingSurface>(find.byType(WritingSurface)).tool, Tool.pen);
    final drag = await tester.startGesture(b);
    const delta = Offset(35, 65);
    await drag.moveBy(delta);
    await drag.up();
    await tester.pump();
    final after = reading.notes[0]!;
    expect(after, hasLength(2));
    for (final (i, trace) in visibleInk(after, page).indexed) {
      expect(trace.stroke.groupKey, before[i].groupKey);
      expect((origin + trace.bounds.center - [a, b][i] - delta).distance, lessThan(.01));
    }
    await tester.tapAt(b.translate(80, 170));
    await tester.pump();
    expect(reading.notes[0], same(after));
    await tester.tap(find.byTooltip('撤销'));
    await tester.pump();
    expect(reading.notes[0], same(before));
    await tester.tap(find.byTooltip('撤销'));
    await tester.pump();
    expect(reading.notes[0]!.single, same(before.first));
    await tester.tapAt(b, kind: pen);
    await tester.pump();
    expect(reading.notes[0], hasLength(2));
  });

  testWidgets('double tap switches groups and a blank tap restores the previous brush', (tester) async {
    final reading = await openSpread(tester);
    final page = tester.widget<PrintedPage>(find.byType(PrintedPage).first).page;
    final a = page.lines[3].glyphBox(2).center;
    final b = a.translate(165, 30);
    const pen = PointerDeviceKind.stylus;
    await tester.tapAt(a, kind: pen);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.tapAt(b, kind: pen);
    await tester.pump();
    await tester.tap(find.byTooltip('荧光笔'));
    await tester.pump();
    final before = reading.notes[0]!;
    await tester.pump(const Duration(milliseconds: 250));
    for (final p in [a, a, b, b]) {
      await tester.tapAt(p);
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(reading.notes[0], same(before));
    final drag = await tester.startGesture(b);
    await drag.moveBy(const Offset(40, 60));
    await drag.up();
    await tester.pump();
    expect(reading.notes[0]!.first, same(before.first));
    expect(reading.notes[0]!.last, isNot(same(before.last)));
    await tester.tapAt(a.translate(100, 170));
    await tester.pump();
    await tester.tapAt(a.translate(100, 170), kind: pen);
    await tester.pump();
    expect(reading.notes[0], hasLength(3));
    expect(reading.notes[0]!.last.marker, isTrue);
  });

  testWidgets('double tap checks the distance even on the same stroke', (tester) async {
    final reading = await openSpread(tester);
    final page = tester.widget<PrintedPage>(find.byType(PrintedPage).first).page;
    final a = page.lines[3].glyphBox(2).center;
    const pen = PointerDeviceKind.stylus;
    final stroke = await tester.startGesture(a, kind: pen);
    await stroke.moveBy(const Offset(0, 60));
    await stroke.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tapAt(a);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(a.translate(0, 17));
    await tester.pump(const Duration(milliseconds: 301));
    final notes = reading.notes[0]!;
    expect(find.byTooltip('纸张同色'), findsNothing);
    expect(notes, hasLength(1));
    await tester.tapAt(a.translate(0, 30));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(a.translate(0, 46));
    await tester.pump(const Duration(milliseconds: 301));
    expect(reading.notes[0], same(notes));
    expect(find.byWidgetPredicate((w) => w is CustomPaint && w.painter is AnchorPainter), findsWidgets);
  });

  testWidgets('a finger single tap on ink turns once and a pen resumes writing from selection', (tester) async {
    final reading = await openSpread(tester);
    final printed = find.byType(PrintedPage).last;
    final page = tester.widget<PrintedPage>(printed).page;
    final point = tester.getTopLeft(printed) + page.lines[3].glyphBox(2).center.translate(200, 0);
    await tester.tapAt(point, kind: PointerDeviceKind.stylus);
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tapAt(point);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tapAt(point);
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('1–2  /  3'), findsOneWidget);
    expect(find.byTooltip('纸张同色'), findsOneWidget);
    await tester.tapAt(point, kind: PointerDeviceKind.stylus);
    await tester.pump();
    expect(find.byTooltip('纸张同色'), findsNothing);
    expect(reading.notes[0], hasLength(2));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tapAt(point);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('1–2  /  3'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 110));
    await tester.pumpAndSettle();
    expect(find.text('3  /  3'), findsOneWidget);
    expect(reading.chapter, 0);
  });

  testWidgets('a single tap and a second pen drag over ink are kept as writing', (tester) async {
    final reading = await openSpread(tester);
    final page = tester.widget<PrintedPage>(find.byType(PrintedPage).first).page;
    final a = page.lines[3].glyphBox(2).center;
    const pen = PointerDeviceKind.stylus;
    await tester.tapAt(a, kind: pen);
    await tester.pump();
    await tester.tapAt(a, kind: pen);
    await tester.pump();
    expect(reading.notes[0], hasLength(2));
    await tester.tapAt(a, kind: pen);
    await tester.pump(const Duration(milliseconds: 80));
    expect(reading.notes[0], hasLength(3));
    expect(find.byTooltip('纸张同色'), findsNothing);
    final next = await tester.startGesture(a, kind: pen);
    await next.moveBy(const Offset(5, 35));
    await next.up();
    await tester.pump();
    expect(reading.notes[0], hasLength(4));
    expect(reading.notes[0]!.last.points.length, greaterThan(1));
  });

  testWidgets('dragging the selected frame moves the right-page note once and keeps its anchor',
      (tester) async {
    final reading = await openSpread(tester);
    final printed = find.byType(PrintedPage).last;
    final page = tester.widget<PrintedPage>(printed).page;
    final origin = tester.getTopLeft(printed);
    final glyph = page.lines[3].glyphBox(2).shift(origin);
    final a = glyph.center, b = a.translate(140, 0);
    const pen = PointerDeviceKind.stylus;
    for (final point in [a, b]) {
      await tester.tapAt(point, kind: pen);
      await tester.pump();
    }
    final before = reading.notes[0]!;
    await tester.tap(find.byTooltip('锚点'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tapAt(b);
    await tester.pump();
    const delta = Offset(50, 80);
    final drag = await tester.startGesture(Offset.lerp(a, b, .5)!);
    await drag.moveBy(delta);
    await tester.pump();
    expect(reading.notes[0], same(before));
    await drag.up();
    await tester.pumpAndSettle();
    final after = reading.notes[0]!;
    for (final (i, trace) in visibleInk(after, page).indexed) {
      expect(trace.stroke.groupKey, before[i].groupKey);
      expect((origin + trace.bounds.center - [a, b][i] - delta).distance, lessThan(.01));
    }
    await tester.tap(find.byTooltip('撤销'));
    await tester.pumpAndSettle();
    expect(reading.notes[0], same(before));
    await tester.tap(find.byTooltip('重做'));
    await tester.pumpAndSettle();
    expect(reading.notes[0], same(after));
    await tester.tapAt(a + delta);
    await tester.pump();
    final cancelled = await tester.startGesture(b + delta);
    await cancelled.moveBy(delta);
    await cancelled.cancel();
    await tester.pumpAndSettle();
    expect(reading.notes[0], same(after));
  });

  test('merge uses a 24dp edge gap, nearest distance and overlap priority', () {
    const box = Rect.fromLTWH(0, 0, 10, 10);
    Rect? match(List<Rect> notes) => AnchorEditor.mergeCandidate(box, notes, (r) => r);
    const edge = Rect.fromLTWH(34, 0, 10, 10);
    const near = Rect.fromLTWH(26, 0, 10, 10);
    const overlap = Rect.fromLTWH(9, 0, 10, 10);
    expect(match([edge]), edge);
    expect(match([edge.shift(const Offset(.01, 0))]), isNull);
    expect(match([const Rect.fromLTWH(28, 28, 10, 10)]), isNull);
    expect(match([edge, near]), near);
    expect(match([near, overlap]), overlap);
  });

  testWidgets('overlap joins the entire writing session to the largest match only', (tester) async {
    final reading = await openSpread(tester);
    final page = tester.widget<PrintedPage>(find.byType(PrintedPage).first).page;
    final origin = page.lines[4].glyphBox(2).center;
    Future<void> write(double x, double y, [Offset? delta]) async {
      final pen = await tester.startGesture(origin.translate(x, y), kind: PointerDeviceKind.stylus);
      if (delta != null) await pen.moveBy(delta);
      await pen.up();
      await tester.pump();
    }
    await write(0, 0);
    await write(60, 55);
    final first = reading.notes[0]!.first;
    await tester.pump(const Duration(seconds: 3));
    await write(90, 0);
    await write(120, 55);
    final second = reading.notes[0]!.last;
    expect(second.groupKey, isNot(first.groupKey));
    await tester.pump(const Duration(seconds: 3));
    await write(160, 20);
    await write(30, 10, const Offset(70, 30));
    await write(90, 20);
    final notes = reading.notes[0]!;
    expect(notes.skip(4).map((s) => s.groupKey), everyElement(first.groupKey));
    expect(notes[2].groupKey, second.groupKey);
    final expected = origin.translate(160, 20);
    expect((notes[4].project(page).single.bounds.center - expected).distance, lessThan(.01));
    await tester.pump(const Duration(seconds: 3));
    await write(20, 20);
    expect(reading.notes[0]!.last.groupKey, first.groupKey);
    await tester.pump(const Duration(seconds: 3));
    await write(185, 20);
    expect(reading.notes[0]!.last.groupKey, first.groupKey);
    await tester.pumpAndSettle();
  });

  testWidgets('two seconds after pen up a separated note shows its anchor and closes the group',
      (tester) async {
    final reading = await openSpread(tester);
    final printed = find.byType(PrintedPage).first;
    final page = tester.widget<PrintedPage>(printed).page;
    final a = page.lines[3].glyphBox(2).center;
    final b = a.translate(180, 4);
    const pen = PointerDeviceKind.stylus;
    final hint = find.byType(AnchorHint);
    await tester.tapAt(a, kind: pen);
    await tester.pump();
    final first = reading.notes[0]!.single;
    await tester.pump(const Duration(milliseconds: 1900));
    expect(hint, findsNothing);
    final next = await tester.startGesture(b, kind: pen);
    await tester.pump(const Duration(seconds: 3));
    expect(hint, findsNothing);
    await next.up();
    await tester.pump();
    final pair = reading.notes[0]!;
    expect(pair.last.groupKey, first.groupKey);
    expect((pair.last.project(page).single.bounds.center - b).distance, lessThan(.01));
    await tester.pump(const Duration(milliseconds: 1999));
    expect(hint, findsNothing);
    await tester.pump(const Duration(milliseconds: 1));
    expect(hint, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 400));
    expect(reading.notes[0], same(pair));
    final third = await tester.startGesture(b.translate(30, 0), kind: pen);
    await tester.pump();
    expect(hint, findsNothing);
    await third.up();
    await tester.pump();
    expect(reading.notes[0]!.last.group, isNot(first.group));
    await tester.pump(const Duration(seconds: 2));
    expect(hint, findsOneWidget);
    await tester.pumpAndSettle();
    expect(hint, findsNothing);
    await tester.tap(find.byTooltip('展开手写工具栏'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('撤销'));
    await tester.pumpAndSettle();
    expect(reading.notes[0], same(pair));
    await tester.tap(find.byTooltip('撤销'));
    await tester.pumpAndSettle();
    expect(reading.notes[0]!.single, same(first));
  });

  test('writing after undo keeps both the old and the new stroke order', () {
    Stroke dot(double x) => Stroke(beginning, null, Colors.black, 2, false, [sample(Offset(x, 0))]);
    final a = dot(1), b = dot(2), c = dot(3);
    final first = StrokeSnapshot.append([], a);
    final second = StrokeSnapshot.append(first, b);
    final branch = StrokeSnapshot.append(first, c);
    expect(first, [a]);
    expect(second, [a, b]);
    expect(branch, [a, c]);
    expect(second.extendsSnapshot(first), isTrue);
    expect(branch.extendsSnapshot(second), isFalse);
  });

  testWidgets('quick strokes survive when the next pen down precedes the frame', (tester) async {
    final reading = await openSpread(tester);
    final page = tester.widget<PrintedPage>(find.byType(PrintedPage).first).page;
    final start = page.lines[4].glyphBox(2).center;
    const pen = PointerDeviceKind.stylus;
    await tester.tapAt(start, kind: pen);
    await tester.tapAt(start.translate(10, 0), kind: pen);
    final third = await tester.startGesture(start.translate(20, 0), kind: pen);
    await tester.pump();
    await third.up();
    await tester.pump();
    final notes = reading.notes[0]!;
    expect(notes, hasLength(3));
    expect(notes.last.groupKey, notes.first.groupKey);
    await tester.pumpAndSettle();
  });

  testWidgets('10,000 strokes keep their groups through rapid writing, erasing and undo', (tester) async {
    final reading = _SpreadReading();
    final original = List.generate(10000, (i) {
      final group = i ~/ 100;
      final p = Offset(group % 10 * 1.3 + i % 10 * .02, group ~/ 10 * 1.3 + i % 100 ~/ 10 * .02);
      return Stroke((block: 4, offset: 2), null, Colors.black, 2, false, [
        sample(p), sample(p.translate(.1, .2)), sample(p.translate(.2, .1)),
      ], group: group);
    });
    reading.notes[0] = original;
    await tester.pumpWidget(MaterialApp(home: Reader(reading)));
    final page = tester.widget<WritingSurface>(find.byType(WritingSurface)).page;
    final first = original.first.project(page).single.samples.first.point;
    final second = original[100].project(page).single.samples.first.point;
    // Join the first note, then cross into the second before the next frame.
    for (var i = 0; i < 8; i++) {
      final start = i == 0 ? first : second.translate(i.toDouble(), 0);
      final pen = await tester.startGesture(start, kind: PointerDeviceKind.stylus);
      await pen.moveBy(const Offset(5, 7));
      await pen.up();
    }
    await tester.pump();
    final notes = reading.notes[0]!;
    expect(notes, hasLength(10008));
    expect(notes.take(10000), original);
    expect(notes.skip(10000).map((s) => s.groupKey), everyElement(original.first.groupKey));
    await tester.tapAt(first, kind: PointerDeviceKind.invertedStylus);
    await tester.pump();
    expect(reading.notes[0], [...original.skip(100), ...notes.skip(10001)]);
    await tester.tap(find.byTooltip('撤销'));
    await tester.pump();
    expect(reading.notes[0], same(notes));
    await tester.pump(const Duration(milliseconds: 250));
    for (var i = 0; i < 2; i++) {
      await tester.tapAt(first);
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(reading.notes[0], same(notes));
    expect(find.byWidgetPredicate((w) => w is CustomPaint && w.painter is AnchorPainter), findsWidgets);
  });

  testWidgets('cached ink preserves old and new strokes across tile edges and a cancelled erase', (tester) async {
    tester.view.devicePixelRatio = 1.5;
    tester.view.physicalSize = const Size(1200, 900);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final page = layout(const Size(800, 600)).pages.first;
    final line = page.lines.first;
    final origin = line.glyphBox(line.start).center;
    Sample at(double x, double y) => sample((Offset(x, y) - origin) / line.unit);
    var strokes = [
      for (var i = 0; i < 32; i++)
        Stroke(page.start, null, Colors.black, 6, false,
            [at(96, 140.0 + i * 2), at(288, 140.0 + i * 2)], group: 1),
    ];
    final key = GlobalKey();
    Widget surface({bool night = false}) => RepaintBoundary(key: key, child: WritingSurface(
      page: page, strokes: strokes, tool: Tool.pen, color: const Color(0xffff0000), width: 8,
      hidden: false, night: night, onEdit: (value) => strokes = value, onTurn: (_) {}, onFocus: () {},
    ));
    Future<void> check(int oldColor) async {
      final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final pixels = await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1.5);
        final bytes = await image.toByteData();
        image.dispose();
        return bytes!;
      });
      int pixel(int x, int y) => pixels!.getUint32((y * 1200 + x) * 4);
      for (final x in [191, 192, 193, 383, 384, 385]) {
        expect(pixel(x, 240), oldColor);
      }
      for (final x in [191, 192, 193]) {
        expect(pixel(x, x + 192), 0xff0000ff);
      }
    }
    await tester.pumpWidget(surface());
    final pen = await tester.startGesture(const Offset(117, 245), kind: PointerDeviceKind.stylus);
    await pen.moveTo(const Offset(139, 267));
    await pen.up();
    await tester.pumpWidget(surface());
    await check(0x000000ff);
    final eraser = await tester.startGesture(const Offset(128, 160), kind: PointerDeviceKind.invertedStylus);
    await tester.pump();
    await eraser.cancel();
    await tester.pump();
    await check(0x000000ff);
    await tester.pumpWidget(surface(night: true));
    await check(0xf5edd8ff);
  });

  testWidgets('erase and undo cover both old and recent strokes after a long note', (tester) async {
    final reading = await openSpread(tester);
    final page = tester.widget<PrintedPage>(find.byType(PrintedPage).first).page;
    final start = page.lines[4].glyphBox(2).center;
    for (var i = 0; i < 151; i++) {
      await tester.tapAt(start.translate(i * 2, 0), kind: PointerDeviceKind.stylus);
      await tester.pump();
    }
    final original = reading.notes[0]!;
    expect(original, hasLength(151));
    expect(original.map((s) => s.groupKey), everyElement(original.first.groupKey));
    for (final point in [start, start.translate(300, 0)]) {
      await tester.tapAt(point, kind: PointerDeviceKind.invertedStylus);
      await tester.pump();
    }
    expect(reading.notes[0], isNot(contains(original.first)));
    expect(reading.notes[0], isNot(contains(original.last)));
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.byTooltip('撤销'));
      await tester.pumpAndSettle();
    }
    expect(reading.notes[0], same(original));
  });

  test('links remain visible over the anchor and inside all four corners', () {
    final page = layout(const Size(800, 600)).pages.first;
    final line = page.lines.firstWhere((l) => l.block == 2);
    final range = PageSelection.forNote(page, line, 6, null);
    final row = range.boxes.single;
    final area = Offset.zero & page.size;
    for (final center in [row.center, row.topCenter, row.bottomCenter, row.centerLeft, row.centerRight,
        area.topLeft, area.topRight, area.bottomLeft, area.bottomRight]) {
      final canvas = TestRecordingCanvas();
      paintNoteLink(canvas, page, range, Rect.fromCenter(center: center, width: 32, height: 16), Colors.teal);
      final dot = canvas.invocations.first.invocation.positionalArguments.first as Offset;
      final path = canvas.invocations.last.invocation.positionalArguments.first as Path;
      expect(area.deflate(5.99).contains(dot), isTrue);
      expect(area.deflate(5.99).contains(path.getBounds().topLeft), isTrue);
      expect(area.deflate(5.99).contains(path.getBounds().bottomRight), isTrue);
      expect(path.computeMetrics().single.length, greaterThan(10));
    }
  });

  testWidgets('reading shows one dotted endpoint per note even over its text', (tester) async {
    final page = layout(const Size(800, 600)).pages.first;
    final line = page.lines.firstWhere((l) => l.block == 2);
    Stroke note(int group, double dx) => Stroke((block: line.block, offset: 6), null,
        Colors.black, 2, false, [sample(Offset(dx, 0))], group: group);
    Future<void> show(List<Stroke> strokes) => tester.pumpWidget(WritingSurface(
      page: page, strokes: strokes, tool: Tool.pen, color: Colors.black, width: 2,
      hidden: false, night: false, onEdit: (_) {}, onTurn: (_) {}, onFocus: () {},
    ));
    final marks = find.byType(CustomPaint).first;
    await show([note(1, 0)]);
    expect(tester.renderObject(marks), paints..path());
    expect(tester.renderObject(marks), paints..circle(radius: 2.8)..path());
    await show([note(1, 4), note(1, 5)]);
    expect(tester.renderObject(marks), paints..path()..circle(radius: 2.8)..path());
    expect(tester.renderObject(marks), isNot(paints..circle()..circle()));
    await show([note(1, 4), note(2, 8)]);
    expect(tester.renderObject(marks), paints..circle()..path()..circle()..path());
  });

  testWidgets('the hint outlines the note, connects to the glyph and magnifies a short link',
      (tester) async {
    await openSpread(tester);
    final page = tester.widget<PrintedPage>(find.byType(PrintedPage).first).page;
    final line = page.lines[3];
    final glyph = line.glyphBox(line.end - 1);
    final hint = find.byType(AnchorHint);
    final paint = find.descendant(of: hint, matching: find.byType(CustomPaint));
    await tester.tapAt(glyph.centerRight.translate(22, 0), kind: PointerDeviceKind.stylus);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 180));
    expect(tester.renderObject(paint), paints..path());
    expect(tester.renderObject(paint), isNot(paints..line()));
    await tester.pump(const Duration(milliseconds: 450));
    expect(tester.renderObject(paint), paints..rrect()..circle(radius: 3.4)..path()..circle());
    expect(tester.renderObject(paint), isNot(paints..paragraph()));
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.renderObject(paint), paints..circle(radius: 3.4)..path()
        ..circle(x: glyph.bottomCenter.dx, y: glyph.bottomCenter.dy, style: PaintingStyle.stroke)
        ..rrect(style: PaintingStyle.fill)..paragraph());
    await tester.pump(const Duration(milliseconds: 1000));
    expect(tester.widget<Opacity>(find.descendant(of: hint, matching: find.byType(Opacity))).opacity,
        inExclusiveRange(0, 1));
    await tester.pumpAndSettle();
    expect(hint, findsNothing);
  });

  testWidgets('reduced motion shows the complete anchor without shortening the hint',
      (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await openSpread(tester);
    final page = tester.widget<PrintedPage>(find.byType(PrintedPage).first).page;
    final glyph = page.lines[3].glyphBox(2);
    await tester.tapAt(glyph.center, kind: PointerDeviceKind.stylus);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    final hint = find.byType(AnchorHint);
    final paint = find.descendant(of: hint, matching: find.byType(CustomPaint));
    expect(tester.renderObject(paint), paints..circle(radius: 3.4)..path()..paragraph());
    await tester.pump(const Duration(seconds: 2));
    expect(tester.renderObject(paint), paints..circle(radius: 3.4)..path()..paragraph());
    await tester.pumpAndSettle();
    expect(hint, findsNothing);
  });

  testWidgets('a timed note keeps the first glyph across margins and stops on page or tool changes',
      (tester) async {
    final reading = await openSpread(tester);
    final printed = find.byType(PrintedPage);
    final page = tester.widget<PrintedPage>(printed.first).page;
    final line = page.lines[4];
    final a = Offset(page.margin - 12, line.box.center.dy);
    final b = a.translate(220, 0);
    Future<void> write(Offset point) async {
      await tester.tapAt(point, kind: PointerDeviceKind.stylus);
      await tester.pump();
    }
    await write(a);
    final first = reading.notes[0]!.single;
    expect(first.margin, -1);
    expect(first.anchor, (block: line.block, offset: 2));
    await write(b);
    final pair = reading.notes[0]!;
    expect(pair.first.groupKey, pair.last.groupKey);
    expect(pair.first.margin, 0);
    expect(pair.first.anchor, first.anchor);
    for (final (i, trace) in visibleInk(pair, page).indexed) {
      expect((trace.bounds.center - [a, b][i]).distance, lessThan(.01));
    }
    final right = tester.getTopLeft(printed.last) + b;
    await write(right);
    final other = reading.notes[0]!.last;
    expect(other.group, isNot(pair.first.group));
    await tester.tap(find.byTooltip('橡皮擦'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('钢笔'));
    await tester.pumpAndSettle();
    await write(right.translate(30, 0));
    expect(reading.notes[0]!.last.group, isNot(other.group));
    await tester.tap(find.byTooltip('下一页'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));
    expect(find.byType(AnchorHint), findsNothing);
  });

  testWidgets('a range ends the current note and never receives a handwriting hint', (tester) async {
    final reading = await openSpread(tester);
    final page = tester.widget<PrintedPage>(find.byType(PrintedPage).first).page;
    final row = page.lines[3];
    const pen = PointerDeviceKind.stylus;
    await tester.tapAt(row.glyphBox(2).center, kind: pen);
    await tester.pump();
    final underline = await tester.startGesture(row.glyphBox(2).center, kind: pen);
    await underline.moveTo(row.glyphBox(row.end - 1).center);
    await underline.up();
    await tester.pump();
    expect(reading.notes[0]!.last.rangeEnd, isNotNull);
    expect(reading.notes[0]!.last.group, isNull);
    await tester.pump(const Duration(seconds: 2));
    expect(find.byType(AnchorHint), findsNothing);
  });

  testWidgets('anchor selection can remove and add strokes, invalid or cancelled drops change nothing',
      (tester) async {
    final reading = await openSpread(tester);
    final printed = find.byType(PrintedPage).first;
    final page = tester.widget<PrintedPage>(printed).page;
    final origin = tester.getTopLeft(printed);
    final glyph = page.lines[3].glyphBox(2).shift(origin);
    final a = glyph.center.translate(-5, 0), b = glyph.center.translate(5, 0);
    final c = origin + page.lines[4].glyphBox(3).center;
    Future<void> tap(Offset point, {PointerDeviceKind kind = PointerDeviceKind.touch}) async {
      await tester.tapAt(point, kind: kind);
      await tester.pumpAndSettle();
    }
    await tap(a, kind: PointerDeviceKind.stylus);
    await tap(b, kind: PointerDeviceKind.stylus);
    await tester.pump(const Duration(seconds: 2));
    await tap(c, kind: PointerDeviceKind.stylus);
    final before = reading.notes[0]!;
    await tester.tap(find.byTooltip('锚点'));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    final dest = origin + page.lines[5].glyphBox(2).center;
    Future<void> dragTo(Offset point, {bool cancel = false}) async {
      final drag = await tester.startGesture(glyph.bottomCenter);
      await drag.moveTo(point);
      await tester.pump();
      await (cancel ? drag.cancel() : drag.up());
      await tester.pumpAndSettle();
    }
    await tap(a);
    await dragTo(dest, cancel: true);
    await tap(a);
    await dragTo(dest.translate(606, 0));
    await dragTo(origin + page.lines[5].glyphBox(0).center);
    expect(reading.notes[0], same(before));
    await tap(b);
    await tap(c);
    await dragTo(dest);
    final after = reading.notes[0]!;
    expect(after.first.anchor, (block: page.lines[5].block, offset: 2));
    expect(after[1], same(before[1]));
    expect(after.last.groupKey, after.first.groupKey);
    expect(after, hasLength(3));
  });

  testWidgets('touch selection copies across pages and commits a single undoable edit', (tester) async {
    final reading = await openSpread(tester);
    final surface = tester.widget<WritingSurface>(find.byType(WritingSurface));
    final origin = tester.getTopLeft(find.byType(WritingSurface));
    final left = surface.page.lines.last, right = surface.rightPage!.lines.first;
    final start = origin + left.glyphBox(2).center;
    final end = origin + right.glyphBox(3).center + const Offset(606, 0);
    final messenger = tester.binding.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));

    Future<void> select() async {
      final touch = await tester.startGesture(start);
      await tester.pump(const Duration(milliseconds: 600));
      await touch.moveTo(end);
      await touch.up();
      await tester.pumpAndSettle();
      expect(find.text('高亮'), findsOneWidget);
      expect(find.byTooltip('拖动工具栏'), findsNothing);
    }

    await select();
    await tester.tap(find.text('复制'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('拖动工具栏'), findsOneWidget);
    expect(copied, '${left.text.substring(2)}\n${right.text.substring(2, 4)}');
    expect(reading.notes, isEmpty);
    await select();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(reading.notes, isEmpty);
    await select();
    await tester.tap(find.text('高亮'));
    await tester.pumpAndSettle();
    final marks = reading.notes[0]!;
    expect(marks, hasLength(2));
    expect(marks.first.anchor, (block: left.block, offset: 2));
    expect(marks.last.rangeEnd, 4);
    expect(marks.every((s) => s.textHighlight), isTrue);
    await tester.tap(find.byTooltip('展开手写工具栏'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('撤销'));
    await tester.pumpAndSettle();
    expect(reading.notes[0], isEmpty);
  });

  testWidgets('selection handles extend a highlight that reflows after reload', (tester) async {
    final reading = await openSpread(tester);
    final page = tester.widget<WritingSurface>(find.byType(WritingSurface)).page;
    final origin = tester.getTopLeft(find.byType(WritingSurface));
    final line = page.lines[3];
    final box = line.glyphBox(3).shift(origin);
    await tester.longPressAt(box.center);
    await tester.pumpAndSettle();
    final handle = Offset(box.left, box.center.dy - line.unit * .59 - 7);
    await tester.dragFrom(handle, line.glyphBox(2).center - line.glyphBox(3).center);
    await tester.pumpAndSettle();
    await tester.tap(find.text('高亮'));
    await tester.pumpAndSettle();
    final mark = Stroke.fromJson(jsonDecode(jsonEncode(reading.notes[0]!.single)));
    expect(mark.anchor.offset, 2);
    expect(mark.rangeEnd, 4);
    final resized = ChapterLayout(reading.book.chapters.first, const Size(120, 760),
        32, 1.9, Colors.black, serif: false);
    addTearDown(resized.dispose);
    final traces = resized.pages.expand(mark.project);
    expect(traces, isNotEmpty);
    expect(traces.every((t) => t.highlightHeight == 32 * 1.18), isTrue);
  });

  testWidgets('touch turns pages, only the stylus draws, palm and cancel do not commit',
      (tester) async {
    final page = layout(const Size(800, 600)).pages.first;
    var strokes = <Stroke>[];
    var turns = 0;
    Widget surface() => WritingSurface(
      page: page, strokes: strokes, tool: Tool.pen, color: Colors.black,
      width: 2, hidden: false, night: false, onEdit: (list) => strokes = list,
      onTurn: (delta) => turns += delta, onFocus: () {},
    );
    await tester.pumpWidget(surface());
    await tester.dragFrom(const Offset(500, 400), const Offset(-150, 0));
    expect(turns, 1);
    expect(strokes, isEmpty);
    final palm = await tester.startGesture(const Offset(500, 500), pointer: 10);
    final pen = await tester.startGesture(const Offset(260, 350),
        pointer: 11, kind: PointerDeviceKind.stylus);
    await pen.moveTo(const Offset(380, 350));
    await palm.moveTo(const Offset(70, 500));
    await pen.up();
    await palm.up();
    expect(strokes, hasLength(1));
    expect(turns, 1);
    await tester.pumpWidget(surface());
    final cancelled = await tester.startGesture(const Offset(80, 350),
        pointer: 12, kind: PointerDeviceKind.stylus);
    await cancelled.cancel();
    expect(strokes, hasLength(1));
    await tester.tapAt(const Offset(320, 350), kind: PointerDeviceKind.invertedStylus);
    expect(strokes, isEmpty);
  });
}

class _SpreadReading extends Reading {
  _SpreadReading() : super(Book('test', '书', '', null, [
    Chapter('一', List.generate(33, (i) => Block('段落 $i'))),
    Chapter('二', List.generate(18, (i) => Block('段落 $i'))),
  ]), Directory.systemTemp, {});

  @override
  Future<void> saveInk() async {}

  @override
  Future<void> savePosition() async {}
}
