import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';

const inkPath = 'Yejian/annotations.json';
const _format = 'app.yejian.ink_reader';
const _maxInkBytes = 48 * 1024 * 1024;

typedef InkPacket = ({String sourceId, Map<String, dynamic> chapters});

// The archive order, timestamps and compression can change on every export.
String editionOf(Archive archive) {
  final files = archive.files.where((f) => f.isFile && f.name != inkPath && f.name != 'mimetype')
      .toList()..sort((a, b) => a.name.compareTo(b.name));
  final entries = [for (final f in files) [f.name, f.size, f.crc32]];
  return sha256.convert(utf8.encode(jsonEncode(entries))).toString();
}

InkPacket? readPacket(Archive archive) {
  final entry = archive.find(inkPath);
  if (entry == null) return null;
  if (entry.size > _maxInkBytes) throw const FormatException('批注文件过大');
  final data = jsonDecode(utf8.decode(entry.content));
  if (data is! Map || data['format'] != _format || data['version'] != 1 ||
      data['sourceId'] is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(data['sourceId']) ||
      data['chapters'] is! Map<String, dynamic>) {
    throw const FormatException('不支持此书的批注格式，未覆盖已有文件');
  }
  return (sourceId: data['sourceId'] as String, chapters: data['chapters'] as Map<String, dynamic>);
}

Uint8List packInk(Uint8List source, String sourceId, Map<String, Object> chapters) =>
    _packInk(source, sourceId, (_) => chapters);

typedef EditChapters = Map<String, dynamic> Function(Map<String, dynamic> chapters);

// The inner files are copied unchanged. Only the app's own JSON is replaced.
Uint8List _packInk(Uint8List source, String sourceId, EditChapters edit) {
  final original = ZipDecoder().decodeBytes(source, throwOnError: true);
  final old = readPacket(original);
  if (old != null && old.sourceId != sourceId) throw const FormatException('书籍标识不匹配');
  final chapters = edit(old?.chapters ?? {});
  final json = utf8.encode(jsonEncode({
    'format': _format, 'version': 1, 'sourceId': sourceId, 'chapters': chapters,
  }));
  if (json.length > _maxInkBytes) throw const FormatException('批注文件过大');
  final result = Archive()
    ..add(ArchiveFile.string('mimetype', 'application/epub+zip')..compression = CompressionType.none);
  for (final entry in original) {
    if (entry.name != inkPath && entry.name != 'mimetype') result.add(entry);
  }
  result.add(ArchiveFile.bytes(inkPath, json));
  return ZipEncoder().encodeBytes(result);
}

void updateBook(({String path, String sourceId, String edition, Map<String, Object> chapters}) job) =>
    editBook(job.path, job.sourceId, job.edition, (_) => job.chapters);

// Runs outside the UI isolate. Keep the previous EPUB until the new one verifies.
void editBook(String path, String sourceId, String edition, EditChapters edit) {
  final file = File(path);
  final temp = File('$path.tmp');
  try {
    final bytes = _packInk(file.readAsBytesSync(), sourceId, edit);
    temp.writeAsBytesSync(bytes, flush: true);
    final check = ZipDecoder().decodeBytes(temp.readAsBytesSync(), verify: true);
    if (readPacket(check)?.sourceId != sourceId || editionOf(check) != edition) {
      throw const FormatException('批注写入校验失败');
    }
    temp.renameSync(file.path);
  } finally {
    if (temp.existsSync()) temp.deleteSync();
  }
}
