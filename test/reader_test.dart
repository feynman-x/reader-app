import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_reader/epub.dart';
import 'package:ink_reader/ink.dart';
import 'package:ink_reader/layout.dart';
import 'package:ink_reader/library.dart';
import 'package:ink_reader/reader.dart';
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

  test('an ink point on an illustration follows image scale and position', () {
    final original = layout(const Size(1200, 540)).pages.first;
    final image = original.lines.firstWhere((l) => l.block == 1);
    Offset spot(BookLine l) => l.box.topLeft + Offset(l.box.width * .3, l.box.height * .7);
    final dot = Stroke.capture(original, [sample(spot(image))], Colors.red, 2, false, []);
    final rotated = layout(const Size(750, 960), font: 27).pages.first;
    final expected = spot(rotated.lines.firstWhere((l) => l.block == 1));
    expect((dot.project(rotated).single.bounds.center - expected).distance, lessThan(.01));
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
    final point = page.lines.first.glyphBox(2).center;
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
    Chapter('一', List.generate(27, (i) => Block('段落 $i'))),
    Chapter('二', List.generate(13, (i) => Block('段落 $i'))),
  ]), Directory.systemTemp, {});

  @override
  Future<void> saveInk() async {}

  @override
  Future<void> savePosition() async {}
}
