import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart' show getCrc32;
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

  int _revision = 0, _packed = 0, _generation = 1;
  final _staged = <int, List<Stroke>>{};
  // Keep one rolling CRC per unmerged file, including records recovered on open.
  final _checksums = <_LogKey, int>{};
  File get epub => File('${directory.path}/book.epub');

  Future<void> saveInk() => _stage(chapter);

  Future<void> _stage(int index) {
    _revision++;
    final generation = _generation;
    final value = notes[index]!;
    return _enqueue(() => _saveChapter(index, value, generation));
  }

  Future<void> _saveChapter(int index, List<Stroke> value, int generation) async {
    // A failed append can leave a partial line. Replace it on the next save.
    final previous = _staged.remove(index);
    final append = previous != null && _extends(value, previous);
    final delta = append ? value.sublist(previous.length) : value;
    final key = (generation: generation, chapter: '$index');
    final record = (start: value.length - delta.length, delta: delta,
        crc: append ? _checksums[key] ?? 0 : 0);
    final (bytes, crc) = delta.length > 1 ? await compute(_encodeRecord, record) : _encodeRecord(record);
    final path = '${directory.path}/ink-$index.$generation.jsonl';
    if (append) {
      await File(path).writeAsBytes(bytes, mode: FileMode.append, flush: true);
    } else {
      await _replace(path, bytes);
    }
    _checksums[key] = crc;
    _staged[index] = value;
  }

  Future<void> flushInk() {
    if (_revision == _packed) return _pending;
    final revision = _revision;
    // Seal these files for the packer. Later strokes are durable independently
    // of the time it takes to compress and verify the EPUB.
    final generation = _generation++;
    final snapshot = Map.of(notes);
    final saved = _enqueue(() async {
      for (final entry in snapshot.entries) {
        if (_staged[entry.key] != entry.value) {
          await _saveChapter(entry.key, entry.value, generation);
        }
      }
    });
    final future = Future.wait([_packing, saved]).then((_) async {
      if (revision <= _packed) return;
      final checksums = Map.of(_checksums)..removeWhere((key, _) => key.generation > generation);
      await compute(_pack, (path: epub.path, sourceId: book.id, edition: book.edition,
          generation: generation, checksums: checksums));
      _checksums.removeWhere((key, _) => key.generation <= generation);
      _packed = revision;
    });
    _packing = future.catchError((Object _) {});
    return future;
  }

  Future<File> exportCopy() async {
    await flushInk();
    return epub;
  }
}

(Uint8List, int) _encodeRecord(({int start, List<Stroke> delta, int crc}) record) {
  final bytes = utf8.encode('${jsonEncode([record.start, record.delta])}\n');
  return (bytes, getCrc32(bytes, record.crc));
}

bool _extends(List<Stroke> strokes, List<Stroke> previous) {
  if (strokes is StrokeSnapshot && strokes.extendsSnapshot(previous)) return true;
  if (strokes.length <= previous.length) return false;
  for (var i = 0; i < previous.length; i++) {
    if (!identical(strokes[i], previous[i])) return false;
  }
  return true;
}

// Serialize replacements so an older save can never overwrite a newer one.
Future<void> _pending = Future.value(), _packing = Future.value();
Future<void> _enqueue(Future<void> Function() task) {
  final future = _pending.then((_) => task());
  _pending = future.catchError((Object _) {});
  return future;
}

Future<void> _write(String path, Object? value) => _enqueue(() => _replace(path, utf8.encode(jsonEncode(value))));

Future<void> _replace(String path, Uint8List data) async {
  final temp = File('$path.tmp');
  await temp.writeAsBytes(data, flush: true);
  await temp.rename(path);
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

  Future<void> deleteBook(String id) async {
    if (id != sampleId && !RegExp(r'^[a-f0-9]{64}$').hasMatch(id)) {
      throw const FormatException('书籍标识无效');
    }
    await Future.wait([_pending, _packing]);
    if (await lastBook() == id) await remember('');
    await Directory('${root.path}/$id').delete(recursive: true);
  }

  Future<List<Entry>> shelf() async {
    await Future.wait([_pending, _packing]);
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
    await Future.wait([_pending, _packing]);
    final incoming = importedBytes == null ? null : await compute(_decode, (importedBytes, null));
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
    final local = useIncoming ? incoming! : await compute(_decode, (bytes, dir.path));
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
    reading._staged.addAll(local.notes);
    if (local.checksums.isNotEmpty) {
      reading._checksums.addAll(local.checksums);
      reading._generation = local.checksums.keys.last.generation + 1;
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

typedef _LogKey = ({int generation, String chapter});
typedef _Checksums = Map<_LogKey, int>;

({Book book, Map<int, List<Stroke>> notes, _Checksums checksums}) _decode((Uint8List, String?) input) {
  final (bytes, directory) = input;
  InkPacket? packet;
  final book = parseEpub(bytes, onInk: (data) => packet = data);
  final chapters = packet?.chapters ?? <String, dynamic>{};
  final checksums = <_LogKey, int>{};
  if (directory != null) _replay(Directory(directory), chapters, checksums);
  final notes = <int, List<Stroke>>{};
  for (final entry in chapters.entries) {
    final index = int.tryParse(entry.key) ?? -1;
    notes[index] = _decodeChapter(book, index, entry.value);
  }
  return (book: book, notes: notes, checksums: checksums);
}

typedef _Log = ({File file, String chapter, int generation});

// Both recovery and packing run in a worker, including decoding the old sidecars.
List<_Log> _replay(Directory directory, Map<String, dynamic> chapters, _Checksums checksums, {int? through}) {
  if (!directory.existsSync()) return [];
  final pattern = RegExp(r'/ink-(\d+)(?:\.json|\.(\d+)\.jsonl)$');
  final files = <_Log>[];
  for (final file in directory.listSync().whereType<File>()) {
    final match = pattern.firstMatch(file.path);
    if (match == null) continue;
    final generation = int.parse(match[2] ?? '0');
    if (through == null || generation <= through) {
      files.add((file: file, chapter: match[1]!, generation: generation));
    }
  }
  files.sort((a, b) => a.generation.compareTo(b.generation));
  final edits = <String, (int, List<dynamic>)>{};
  for (final log in files) {
    final bytes = log.file.readAsBytesSync();
    checksums[(generation: log.generation, chapter: log.chapter)] = getCrc32(bytes);
    final text = utf8.decode(bytes);
    if (log.generation == 0) {
      final data = jsonDecode(text);
      if (data is! List) throw const FormatException('批注记录不完整');
      edits[log.chapter] = (0, data);
      continue;
    }
    // A newline commits a record. Never append to a recovered, possibly torn file.
    for (final line in LineSplitter.split(text, 0, text.lastIndexOf('\n') + 1)) {
      if (jsonDecode(line) case [int start, List delta] when start >= 0) {
        if (start == 0 || !edits.containsKey(log.chapter)) edits[log.chapter] = (start, []);
        final (base, changes) = edits[log.chapter]!;
        if (start != base + changes.length) throw const FormatException('批注记录不连续');
        changes.addAll(delta);
      } else {
        throw const FormatException('批注记录不完整');
      }
    }
  }
  for (final entry in edits.entries) {
    // The EPUB may already include these records if cleanup was interrupted.
    final (start, changes) = entry.value;
    final strokes = chapters[entry.key] ??= <dynamic>[];
    if (strokes is! List || start > strokes.length) throw const FormatException('批注记录不完整');
    strokes.length = start;
    strokes.addAll(changes);
  }
  return files;
}

void _pack(({String path, String sourceId, String edition, int generation, _Checksums checksums}) job) {
  late final List<_Log> logs;
  editBook(job.path, job.sourceId, job.edition, (chapters) {
    final checksums = <_LogKey, int>{};
    logs = _replay(File(job.path).parent, chapters, checksums, through: job.generation);
    if (!mapEquals(checksums, job.checksums)) throw const FormatException('批注记录缺失或损坏');
    chapters.removeWhere((key, value) => (value as List).isEmpty);
    return chapters;
  });
  for (final log in logs) {
    log.file.deleteSync();
  }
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
