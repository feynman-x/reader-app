import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_reader/epub.dart';
import 'package:ink_reader/epub_ink.dart';
import 'package:ink_reader/ink.dart';
import 'package:ink_reader/library.dart';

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

  test('invalid annotation data is rejected before changing a local book', () async {
    final reading = await library.read(importedBytes: source);
    final bad = packInk(source, reading.book.id, {'999': [stroke]});
    await expectLater(library.read(importedBytes: bad), throwsFormatException);
    expect(await reading.epub.readAsBytes(), source);
    expect(await library.shelf(), hasLength(1));
  });
}
