import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'epub.dart';
import 'ink.dart';
import 'layout.dart';

class Entry {
  final String id, title, author, section;
  final File? cover;
  final double progress;
  Entry(this.id, this.title, this.author, this.cover, this.section, this.progress);
}

class Reading {
  final Book book;
  final Directory directory;
  final Map<int, List<Stroke>> notes = {};
  int chapter, paper;
  double font, spacing;
  bool landscapeSpread;
  Anchor anchor;
  Reading(this.book, this.directory, Map state)
      : chapter = state['chapter'] ?? 0, paper = state['paper'] ?? 0,
        font = state['font'] ?? 21.0, spacing = state['spacing'] ?? 1.9,
        landscapeSpread = state['landscapeSpread'] ?? true,
        anchor = (block: state['block'] ?? 0, offset: state['offset'] ?? 0);

  double get progress {
    final preceding = book.chapters.take(chapter).fold<int>(0, (sum, c) => sum + c.length);
    final blocks = book.chapters[chapter].blocks.take(anchor.block);
    final offset = blocks.fold<int>(anchor.offset, (sum, b) => sum + b.length);
    return (preceding + offset) / book.chapters.fold<int>(0, (sum, c) => sum + c.length);
  }

  Future<void> savePosition() => _write('${directory.path}/position.json', {
    'chapter': chapter, 'block': anchor.block, 'offset': anchor.offset,
    'font': font, 'spacing': spacing, 'paper': paper,
    'landscapeSpread': landscapeSpread,
    'progress': progress, 'section': book.chapters[chapter].title,
  });

  Future<void> saveInk() => _write('${directory.path}/ink-$chapter.json', notes[chapter]);
}

// Serialize replacements so an older save can never overwrite a newer one.
Future<void> _pending = Future.value();
Future<void> _write(String path, Object? value) {
  final future = _pending.then((_) async {
    final temp = File('$path.tmp');
    final data = value is List<Stroke> ? await compute(jsonEncode, value) : jsonEncode(value);
    await temp.writeAsString(data, flush: true);
    await temp.rename(path);
  });
  _pending = future.catchError((Object _) {});
  return future;
}

Future<Map> _read(String path) async {
  final file = File(path);
  return await file.exists() ? jsonDecode(await file.readAsString()) : {};
}

class Library {
  static const sampleId = 'river';
  final Directory root;
  Library(this.root);

  static Future<Library> open() async {
    final base = await getApplicationSupportDirectory();
    return Library(await Directory('${base.path}/books').create(recursive: true));
  }

  Future<String> lastBook() async {
    final file = File('${root.path}/last');
    return await file.exists() ? await file.readAsString() : sampleId;
  }

  Future<void> remember(String id) async {
    await File('${root.path}/last').writeAsString(id);
  }

  Future<List<Entry>> shelf() async {
    await _pending;
    final books = <Entry>[];
    final dates = <String, DateTime>{};
    await for (final dir in root.list()) {
      if (dir is! Directory) continue;
      final meta = await _read('${dir.path}/info.json');
      if (meta.isEmpty) continue;
      final state = await _read('${dir.path}/position.json');
      final cover = File('${dir.path}/cover');
      final id = meta['id'] as String;
      dates[id] = (await dir.stat()).modified;
      books.add(Entry(id, meta['title'], meta['author'], await cover.exists() ? cover : null,
          state['section'] ?? '', state['progress'] ?? 0.0));
    }
    books.sort((a, b) => dates[b.id]!.compareTo(dates[a.id]!));
    return books;
  }

  Future<Reading> read({String? id, Uint8List? importedBytes}) async {
    await _pending;
    final sample = id == sampleId;
    final bytes = importedBytes ?? (sample
        ? (await rootBundle.load('assets/river.epub')).buffer.asUint8List()
        : await File('${root.path}/$id/book.epub').readAsBytes());
    final book = await compute(parseEpub, bytes);
    id = sample ? sampleId : book.id;
    final dir = await Directory('${root.path}/$id').create(recursive: true);
    if (!await File('${dir.path}/info.json').exists()) {
      if (!sample) await File('${dir.path}/book.epub').writeAsBytes(bytes, flush: true);
      if (book.cover != null) await File('${dir.path}/cover').writeAsBytes(book.cover!);
      await _write('${dir.path}/info.json',
          {'id': id, 'title': book.title, 'author': book.author});
    }
    final reading = Reading(book, dir, await _read('${dir.path}/position.json'));
    await for (final file in dir.list()) {
      final match = RegExp(r'/ink-(\d+)\.json$').firstMatch(file.path);
      if (match == null || file is! File) continue;
      final data = jsonDecode(await file.readAsString()) as List;
      reading.notes[int.parse(match[1]!)] = [
        for (final stroke in data) Stroke.fromJson(stroke),
      ];
    }
    await remember(id);
    return reading;
  }
}
