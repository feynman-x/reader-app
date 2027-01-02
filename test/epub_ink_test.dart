import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_reader/epub.dart';
import 'package:ink_reader/epub_ink.dart';
import 'package:ink_reader/ink.dart';
import 'package:ink_reader/library.dart';
import 'package:ink_reader/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final source = File('assets/river.epub').readAsBytesSync();
  final stroke = Stroke((block: 2, offset: 6), 12, Colors.green, 2.2, false, [
    (point: const Offset(.2, .5), pressure: .76),
    (point: const Offset(.9, .4), pressure: .45),
  ]);
  final dot = Stroke((block: 1, offset: 0), null, Colors.blue, 12, true, [
    (point: const Offset(.2, .3), pressure: 1.0),
  ]);
  late Library library;
  late Directory base;
  setUp(() async {
    base = await Directory.systemTemp.createTemp('yejian-ink-');
    library = Library(await Directory('${base.path}/books').create());
  });
  tearDown(() => base.delete(recursive: true));

  testWidgets('shelf deletion requires confirmation and can be cancelled', (tester) async {
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => base.path);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.runAsync(() async {
      await library.read(importedBytes: source);
      await library.remember('');
    });
    await tester.pumpWidget(const InkReader());
    Future<void> waitForShelf() async {
      for (var i = 0; i < 100 && find.byType(CircularProgressIndicator).evaluate().isNotEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump();
      }
      expect(find.byType(CircularProgressIndicator), findsNothing);
    }
    await waitForShelf();
    for (final action in ['取消', '删除']) {
      await tester.longPress(find.text('山水之间').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除书籍'));
      await tester.pumpAndSettle();
      expect(find.text('删除《山水之间》？'), findsOneWidget);
      await tester.tap(find.text(action));
      await tester.pump();
      await waitForShelf();
      await tester.pumpAndSettle();
    }
    expect(find.text('山水之间'), findsNothing);
  });

  test('deleting a book removes only its local data and clears its resume entry', () async {
    final original = await File('${base.path}/original.epub').writeAsBytes(source);
    final book = await library.read(importedBytes: await original.readAsBytes());
    final id = await library.lastBook();
    await library.read(id: Library.sampleId);
    await library.remember(id);
    await book.savePosition();
    book.notes[0] = [stroke];
    await book.saveInk();
    final packing = book.flushInk();
    await library.deleteBook(id);
    await packing;
    expect(await book.directory.exists(), isFalse);
    expect(await original.readAsBytes(), source);
    expect(await library.lastBook(), isEmpty);
    expect((await library.shelf()).single.id, Library.sampleId);
    await library.deleteBook(Library.sampleId);
    expect(await library.shelf(), isEmpty);
    expect(await library.lastBook(), isEmpty);
    expect((await library.read(importedBytes: source)).notes, isEmpty);
  });

  test('note backgrounds survive EPUB export and older strokes stay transparent', () async {
    final book = await library.read(importedBytes: source);
    final notes = [for (final style in NoteBackground.values)
      Stroke((block: 2, offset: 4), null, Colors.black, 2, false, dot.points,
          group: style.index, background: style, opposite: true), stroke];
    book.notes[0] = notes;
    await book.saveInk();
    final bytes = await (await book.exportCopy()).readAsBytes();
    final other = Library(await Directory('${base.path}/other').create());
    final imported = await other.read(importedBytes: bytes);
    expect(imported.notes[0]!.map((s) => s.background), [...NoteBackground.values, null]);
    expect(imported.notes[0]!.map((s) => s.opposite), [true, true, true, true, false]);
    expect(stroke.toJson(), isNot(contains('opposite')));
    expect(stroke.toJson(), isNot(contains('background')));
  });

  test('export includes recent ink, preserves all book entries and reloads on an empty shelf', () async {
    final original = await File('${base.path}/original.epub').writeAsBytes(source);
    final book = await library.read(importedBytes: await original.readAsBytes());
    book.notes[0] = [stroke];
    await book.saveInk();
    book.chapter = 1;
    book.notes[1] = [dot];
    final save = book.saveInk();
    final copy = await book.exportCopy();
    await save;
    final data = await copy.readAsBytes();
    expect(await original.readAsBytes(), source);
    expect(parseEpub(data).id, book.book.id);
    final decoded = ZipDecoder().decodeBytes(data, verify: true);
    expect(decoded.first.name, 'mimetype');
    expect(decoded.first.compression, CompressionType.none);
    expect(ByteData.sublistView(data).getUint16(28, Endian.little), 0);
    final input = ZipDecoder().decodeBytes(source);
    expect(decoded.length, input.length + 1);
    for (final entry in input) {
      expect(decoded.find(entry.name)!.content, entry.content, reason: entry.name);
    }
    final other = Library(await Directory('${base.path}/other').create());
    final imported = await other.read(importedBytes: data);
    expect(jsonEncode(imported.notes[0]), jsonEncode([stroke]));
    expect(jsonEncode(imported.notes[1]), jsonEncode([dot]));
    imported.notes[1] = [];
    await imported.saveInk();
    final edited = await (await imported.exportCopy()).readAsBytes();
    expect(readPacket(ZipDecoder().decodeBytes(edited))!.chapters.keys, ['0']);
    final reopened = await other.read(id: await other.lastBook());
    expect(reopened.notes.keys, [0]);
    expect((await other.shelf()).length, 1);
  });

  test('sample migration, interrupted edits and repeated imports preserve the latest local ink', () async {
    final dir = await Directory('${library.root.path}/river').create();
    final cache = File('${dir.path}/ink-0.json');
    await cache.writeAsString(jsonEncode([stroke]));
    final old = await library.read(id: Library.sampleId);
    final first = await (await old.exportCopy()).readAsBytes();
    expect(await cache.exists(), isFalse);
    expect(old.notes[0]!.single.points, stroke.points);
    old.notes[0] = [stroke, dot];
    await old.saveInk();
    final recovered = await library.read(id: Library.sampleId);
    expect(recovered.notes[0], hasLength(2));
    await recovered.flushInk();
    final merged = await library.read(importedBytes: first);
    expect(merged.notes[0], hasLength(2));
    expect((await library.shelf()), hasLength(1));
    expect(await library.lastBook(), Library.sampleId);
  });

  test('the first pen lift after opening 10,000 strokes writes only the new stroke', () async {
    final data = packInk(source, parseEpub(source).id, {'0': List.filled(10000, stroke)});
    final reading = await library.read(importedBytes: data);
    reading.notes[0] = [...reading.notes[0]!, dot];
    await reading.saveInk();
    final log = File('${reading.directory.path}/ink-0.1.jsonl');
    expect(await log.readAsString(), '${jsonEncode([10000, [dot]])}\n');
    // Termination halfway through the next record must preserve every committed one.
    await log.writeAsString('[10001,[{', mode: FileMode.append);
    final restored = await library.read(id: reading.book.id);
    expect(restored.notes[0], hasLength(10001));
    expect(restored.notes[0]!.last.points, dot.points);
    restored.notes[0] = [...restored.notes[0]!, stroke];
    await restored.saveInk();
    await restored.flushInk();
    final reopened = await library.read(id: reading.book.id);
    expect(reopened.notes[0], hasLength(10002));
    expect(reopened.notes[0]!.last.points, stroke.points);
  });

  test('a pack seals only prior strokes and recovery can safely replay an already packed log', () async {
    final reading = await library.read(importedBytes: source);
    reading.notes[0] = [stroke];
    await reading.saveInk();
    reading.notes[0] = [stroke, stroke];
    await reading.saveInk();
    final log = File('${reading.directory.path}/ink-0.1.jsonl');
    final old = await log.readAsString();
    final packing = reading.flushInk();
    reading.notes[0] = [stroke, stroke, dot];
    await reading.saveInk();
    await packing;
    final archive = ZipDecoder().decodeBytes(await reading.epub.readAsBytes());
    expect(readPacket(archive)!.chapters['0'], hasLength(2));
    expect(await log.exists(), isFalse);
    // Simulate termination after replacing the EPUB, before deleting the old log.
    await log.writeAsString(old);
    final restored = await library.read(id: reading.book.id);
    expect(jsonEncode(restored.notes[0]), jsonEncode([stroke, stroke, dot]));
    restored.notes[0] = [dot];
    final undo = restored.saveInk();
    restored.notes[0] = [dot, stroke];
    final next = restored.saveInk();
    await Future.wait([undo, next]);
    final reopened = await library.read(id: reading.book.id);
    expect(jsonEncode(reopened.notes[0]), jsonEncode([dot, stroke]));
    final exported = await (await reopened.exportCopy()).readAsBytes();
    final merged = await library.read(importedBytes: exported);
    expect(jsonEncode(merged.notes[0]), jsonEncode([dot, stroke]));
  });

  test('a broken committed record is rejected without overwriting the EPUB', () async {
    final reading = await library.read(importedBytes: source);
    reading.notes[0] = [stroke];
    await reading.saveInk();
    final log = File('${reading.directory.path}/ink-0.1.jsonl');
    await log.writeAsString('[2,[]]\n', mode: FileMode.append);
    await expectLater(reading.flushInk(), throwsFormatException);
    await expectLater(library.read(id: reading.book.id), throwsFormatException);
    expect(await reading.epub.readAsBytes(), source);
    expect(await log.exists(), isTrue);
  });

  test('packing rejects missing, shortened or changed logs even with the same stroke count', () async {
    final original = packInk(source, parseEpub(source).id, {'0': [stroke]});
    final reading = await library.read(importedBytes: original);
    reading.notes[0] = [dot];
    await reading.saveInk();
    final log = File('${reading.directory.path}/ink-0.1.jsonl');
    final saved = await log.readAsString();
    await log.delete();
    await expectLater(reading.flushInk(), throwsFormatException);
    for (final damaged in [saved.trimRight(), '[0,[{}]]\n', '${jsonEncode([0, [stroke]])}\n']) {
      await log.writeAsString(damaged);
      await expectLater(reading.flushInk(), throwsFormatException);
      expect(await log.readAsString(), damaged);
      expect(await reading.epub.readAsBytes(), original);
    }
    await log.writeAsString(saved);
    await reading.flushInk();
    expect((await library.read(id: reading.book.id)).notes[0]!.single.points, dot.points);
  });

  test('invalid annotation data is rejected before changing a local book', () async {
    final reading = await library.read(importedBytes: source);
    final bad = packInk(source, reading.book.id, {'999': [stroke]});
    await expectLater(library.read(importedBytes: bad), throwsFormatException);
    expect(await reading.epub.readAsBytes(), source);
    expect(await library.shelf(), hasLength(1));
  });
}
