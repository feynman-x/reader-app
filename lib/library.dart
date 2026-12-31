import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'epub.dart';
import 'epub_ink.dart';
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
  bool serif, landscapeSpread;
  Anchor anchor;
  Offset barPosition;
  Reading(this.book, this.directory, Map state)
      : chapter = state['chapter'] ?? 0, paper = state['paper'] ?? 0,
        font = state['font'] ?? 21.0, spacing = state['spacing'] ?? 1.9,
        serif = state['serif'] ?? true,
        landscapeSpread = state['landscapeSpread'] ?? true,
        barPosition = Offset(state['barX'] ?? .5, state['barY'] ?? 1.0),
        anchor = (block: state['block'] ?? 0, offset: state['offset'] ?? 0);

  double get progress {
    final preceding = book.chapters.take(chapter).fold<int>(0, (sum, c) => sum + c.length);
    final blocks = book.chapters[chapter].blocks.take(anchor.block);
    final offset = blocks.fold<int>(anchor.offset, (sum, b) => sum + b.length);
    return (preceding + offset) / book.chapters.fold<int>(0, (sum, c) => sum + c.length);
  }

  Future<void> savePosition() => _write('${directory.path}/position.json', {
    'chapter': chapter, 'block': anchor.block, 'offset': anchor.offset,
    'font': font, 'serif': serif, 'spacing': spacing, 'paper': paper,
    'landscapeSpread': landscapeSpread,
    'barX': barPosition.dx, 'barY': barPosition.dy,
    'progress': progress, 'section': book.chapters[chapter].title,
  });

  int _revision = 0, _packed = 0;
  File get epub => File('${directory.path}/book.epub');

  Future<void> saveInk() => _stage(chapter);

  Future<void> _stage(int index) {
    _revision++;
    return _write('${directory.path}/ink-$index.json', notes[index]);
  }

  Future<void> flushInk() {
    if (_revision == _packed) return _pending;
    final revision = _revision;
    final chapters = <String, Object>{
      for (final entry in notes.entries)
        if (entry.value.isNotEmpty) '${entry.key}': entry.value,
    };
    return _enqueue(() async {
      if (revision <= _packed) return;
      await compute(updateBook, (path: epub.path, sourceId: book.id, edition: book.edition, chapters: chapters));
      // Sidecars also recover edits if the app was killed during repacking.
      for (final index in notes.keys.toList()) {
        final cache = File('${directory.path}/ink-$index.json');
        if (await cache.exists()) await cache.delete();
      }
      _packed = revision;
    });
  }

  Future<File> exportCopy() async {
    await flushInk();
    return epub;
  }
}

// Serialize replacements so an older save can never overwrite a newer one.
Future<void> _pending = Future.value();
Future<void> _enqueue(Future<void> Function() task) {
  final future = _pending.then((_) => task());
  _pending = future.catchError((Object _) {});
  return future;
}

Future<void> _write(String path, Object? value) {
  return _enqueue(() async {
    final temp = File('$path.tmp');
    final data = value is List<Stroke> ? await compute(jsonEncode, value) : jsonEncode(value);
    await temp.writeAsString(data, flush: true);
    await temp.rename(path);
  });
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
    final incoming = importedBytes == null ? null : await compute(_decode, importedBytes);
    if (incoming != null) {
      id = incoming.book.id;
      if (await Directory('${root.path}/$sampleId').exists() &&
          id == sha256.convert(await _sampleBytes()).toString()) {
        id = sampleId;
      }
    }
    if (id == null) throw const FormatException('缺少书籍');
    final dir = Directory('${root.path}/$id');
    final file = File('${dir.path}/book.epub');
    final exists = await file.exists();
    final useIncoming = !exists && id != sampleId;
    final bytes = exists ? await file.readAsBytes() : useIncoming ? importedBytes : await _sampleBytes();
    if (bytes == null) throw const FormatException('本地书籍文件不存在');
    final local = useIncoming ? incoming! : await compute(_decode, bytes);
    final book = local.book;
    if (incoming != null && incoming.book.edition != book.edition) {
      throw const FormatException('书籍内容与本地版本不符，未合并批注');
    }

    await dir.create(recursive: true);
    if (!exists) {
      final temp = File('${file.path}.tmp');
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(file.path);
    }
    if (!await File('${dir.path}/info.json').exists()) {
      if (book.cover != null) await File('${dir.path}/cover').writeAsBytes(book.cover!);
      await _write('${dir.path}/info.json',
          {'id': id, 'title': book.title, 'author': book.author});
    }
    final reading = Reading(book, dir, await _read('${dir.path}/position.json'));
    reading.notes.addAll(local.notes);
    // Old versions and interrupted sessions may have newer chapter snapshots.
    await for (final file in dir.list()) {
      final match = RegExp(r'/ink-(\d+)\.json$').firstMatch(file.path);
      if (match == null || file is! File) continue;
      final index = int.parse(match[1]!);
      reading.notes[index] = _decodeChapter(book, index, jsonDecode(await file.readAsString()));
      reading._revision++;
    }
    if (incoming != null && !useIncoming) {
      for (final entry in incoming.notes.entries) {
        final current = reading.notes[entry.key] ?? const <Stroke>[];
        final seen = current.map(jsonEncode).toSet();
        final extra = entry.value.where((s) => seen.add(jsonEncode(s))).toList();
        if (extra.isEmpty) continue;
        reading.notes[entry.key] = [...current, ...extra];
        await reading._stage(entry.key);
      }
    }
    await remember(id);
    return reading;
  }
}

Future<Uint8List> _sampleBytes() async =>
    (await rootBundle.load('assets/river.epub')).buffer.asUint8List();

({Book book, Map<int, List<Stroke>> notes}) _decode(Uint8List bytes) {
  InkPacket? packet;
  final book = parseEpub(bytes, onInk: (data) => packet = data);
  final notes = <int, List<Stroke>>{};
  for (final entry in packet?.chapters.entries ?? const <MapEntry<String, dynamic>>[]) {
    final index = int.tryParse(entry.key) ?? -1;
    notes[index] = _decodeChapter(book, index, entry.value);
  }
  return (book: book, notes: notes);
}

List<Stroke> _decodeChapter(Book book, int chapter, dynamic data) {
  try {
    final blocks = book.chapters[chapter].blocks;
    return [
      for (final raw in data as List) _checkedStroke(blocks, Stroke.fromJson(raw)),
    ];
  } catch (_) {
    throw const FormatException('批注数据不完整或位置无效');
  }
}

Stroke _checkedStroke(List<Block> blocks, Stroke stroke) {
  final length = blocks[stroke.anchor.block].length;
  final end = stroke.rangeEnd ?? stroke.anchor.offset + 1;
  final last = stroke.anchorEnd;
  if (last != null && (last.block < stroke.anchor.block || last.block >= blocks.length ||
      last.offset < 0 || last.offset >= blocks[last.block].length || blocks[last.block].image != null ||
      (last.block == stroke.anchor.block && last.offset <= stroke.anchor.offset))) {
    throw const FormatException('批注范围无效');
  }
  if (stroke.anchor.offset < 0 || end <= stroke.anchor.offset || end > length ||
      stroke.margin.abs() > 1 || stroke.width <= 0 || stroke.width > 100 ||
      stroke.points.isEmpty || stroke.points.any((s) => !s.point.isFinite ||
          s.pressure < 0 || s.pressure > 1)) {
    throw const FormatException('批注位置无效');
  }
  return stroke;
}
