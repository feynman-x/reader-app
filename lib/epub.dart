import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;
import 'package:image_size_getter/image_size_getter.dart';
import 'package:path/path.dart' as path;
import 'package:xml/xml.dart';

import 'epub_ink.dart';

class Book {
  final String id, title, author;
  final Uint8List? cover;
  final List<Chapter> chapters;
  final String edition;
  Book(this.id, this.title, this.author, this.cover, this.chapters, {this.edition = ''});
}

class Chapter {
  final String title;
  final List<Block> blocks;
  late final int length = blocks.fold<int>(0, (sum, b) => sum + b.length);
  Chapter(this.title, this.blocks);
}

class Block {
  final String text;
  final bool heading;
  final Uint8List? image;
  final double aspect;
  late final String printed = !heading && RegExp(r'[\u3000-\u9fff]').hasMatch(text)
      ? '　　$text' : text;
  int get length => image == null ? printed.length : 1;
  Block(this.text, {this.heading = false, this.image, this.aspect = 1});
}

// Resolve references inside the archive only. Never extract paths or load URLs.
String _resolve(String base, String href) {
  final value = href.split('#').first.split('?').first;
  final decoded = Uri.decodeComponent(value);
  return path.posix.normalize(path.posix.join(path.posix.dirname(base), decoded));
}

Iterable<XmlElement> _elements(XmlNode node, String name) =>
    node.descendantElements.where((e) => e.name.local == name);

Book parseEpub(Uint8List bytes, {void Function(InkPacket)? onInk}) {
  final zip = ZipDecoder().decodeBytes(bytes);
  final files = <String, ArchiveFile>{};
  var total = 0;
  for (final file in zip.files) {
    if (!file.isFile || file.name == inkPath) continue;
    total += file.size;
    if (total > 256 * 1024 * 1024 || file.size > 48 * 1024 * 1024) {
      throw const FormatException('书籍解压后过大');
    }
    files[path.posix.normalize(file.name)] = file;
  }

  String read(String name) {
    final entry = files[name];
    if (entry == null) throw const FormatException('EPUB 缺少必要文件');
    final data = entry.content;
    if (data.length >= 2 && (data[0] == 0xff && data[1] == 0xfe ||
        data[0] == 0xfe && data[1] == 0xff)) {
      final endian = data[0] == 0xff ? Endian.little : Endian.big;
      final buffer = ByteData.sublistView(data);
      return String.fromCharCodes([
        for (var i = 2; i + 1 < data.length; i += 2) buffer.getUint16(i, endian),
      ]);
    }
    return utf8.decode(data, allowMalformed: true);
  }

  final container = XmlDocument.parse(read('META-INF/container.xml'));
  final opf = _elements(container, 'rootfile').first.getAttribute('full-path')!;
  final doc = XmlDocument.parse(read(opf));
  String metadata(String key) => _elements(doc, key).firstOrNull?.innerText.trim() ?? '';
  final items = <String, String>{};
  String? nav, ncx, coverPath;
  for (final item in _elements(doc, 'item')) {
    final href = _resolve(opf, item.getAttribute('href')!);
    items[item.getAttribute('id')!] = href;
    final properties = item.getAttribute('properties')?.split(' ') ?? [];
    if (properties.contains('nav')) nav = href;
    if (properties.contains('cover-image')) coverPath = href;
    if (item.getAttribute('media-type') == 'application/x-dtbncx+xml') ncx = href;
  }
  for (final meta in _elements(doc, 'meta')) {
    if (meta.getAttribute('name') == 'cover') coverPath ??= items[meta.getAttribute('content')];
  }

  final titles = <String, String>{};
  if (nav != null && files.containsKey(nav)) {
    final toc = html.parse(read(nav)).querySelectorAll('nav');
    final list = toc.where((e) => e.attributes['epub:type'] == 'toc').firstOrNull ?? toc.firstOrNull;
    for (final link in list?.querySelectorAll('a[href]') ?? <Element>[]) {
      titles[_resolve(nav, link.attributes['href']!)] ??= link.text.trim();
    }
  } else if (ncx != null && files.containsKey(ncx)) {
    final points = html.parse(read(ncx)).querySelectorAll('navpoint');
    for (final point in points) {
      final href = point.querySelector('content')?.attributes['src'];
      final label = point.querySelector('navlabel')?.text.trim();
      if (href != null && label != null) titles[_resolve(ncx, href)] ??= label;
    }
  }

  final chapters = <Chapter>[];
  for (final ref in _elements(doc, 'itemref')) {
    final file = items[ref.getAttribute('idref')];
    if (file == null || !files.containsKey(file)) continue;
    final page = html.parse(read(file));
    final blocks = <Block>[];
    final text = StringBuffer();
    void flush({bool heading = false}) {
      final line = text.toString().replaceAll(RegExp(r'[ \t\r\n]+'), ' ').trim();
      text.clear();
      if (line.isNotEmpty) blocks.add(Block(line, heading: heading));
    }

    void visit(Node node) {
      if (node is Text) {
        text.write(node.data);
        return;
      }
      if (node is! Element) return;
      final tag = node.localName;
      if (const {'script', 'style', 'rt', 'rp', 'noscript'}.contains(tag) ||
          node.attributes.containsKey('hidden')) {
        return;
      }
      if (tag == 'img' || tag == 'image') {
        flush();
        final src = node.attributes['src'] ?? node.attributes['href'] ??
            node.attributes['xlink:href'] ?? node.attributes.entries
                .where((e) => e.key.toString() == 'xlink:href').firstOrNull?.value;
        if (src == null) return;
        final key = _resolve(file, src);
        final image = files[key]?.content;
        if (image != null) {
          try {
            final size = ImageSizeGetter.getSizeResult(MemoryInput(image)).size;
            if (size.width > 0 && size.height > 0) {
              blocks.add(Block(node.attributes['alt'] ?? '', image: image,
                  aspect: size.width / size.height));
              coverPath ??= key;
              return;
            }
          } catch (_) {
            // Unsupported image formats fall back to the book's description.
          }
        }
        text.write(node.attributes['alt'] ?? '');
        return;
      }
      final heading = const {'h1','h2','h3','h4','h5','h6'}.contains(tag);
      final boundary = heading || const {
        'p','br','div','section','article','aside','pre','blockquote',
        'li','tr','dt','dd','figure','figcaption','hr',
      }.contains(tag);
      if (boundary) flush();
      if (tag == 'td' || tag == 'th') text.write(' ');
      for (final child in node.nodes) {
        visit(child);
      }
      if (boundary) flush(heading: heading);
    }

    visit(page.body!);
    flush();
    if (blocks.isEmpty) continue;
    final title = [
      titles[file], blocks.where((b) => b.heading).firstOrNull?.text,
      page.querySelector('title')?.text.trim(), '第 ${chapters.length + 1} 节',
    ].whereType<String>().firstWhere((s) => s.isNotEmpty);
    chapters.add(Chapter(title, blocks));
  }
  if (chapters.isEmpty) throw const FormatException('没有可读取的 EPUB 正文');
  final title = metadata('title');
  final packet = readPacket(zip);
  if (packet != null) onInk?.call(packet);
  return Book(packet?.sourceId ?? sha256.convert(bytes).toString(),
      title.isEmpty ? '未命名书籍' : title, metadata('creator'), files[coverPath]?.content, chapters,
      edition: editionOf(zip));
}
