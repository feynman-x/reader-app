import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'epub.dart';

typedef Anchor = ({int block, int offset});
const beginning = (block: 0, offset: 0);

class BookLine {
  final int block, start, end;
  final Rect box;
  final double unit;
  final Offset origin;
  final ui.Paragraph? paragraph;
  final String text;
  final String? fontFamily;

  BookLine(this.block, this.start, this.end, this.box, this.unit,
      this.origin, this.paragraph, [this.text = '', this.fontFamily]);

  bool contains(Anchor anchor) =>
      block == anchor.block && start <= anchor.offset && anchor.offset < end;

  int nearestGlyph(double x) {
    final glyph = paragraph?.getClosestGlyphInfoForOffset(box.centerLeft.translate(
        x - box.left, 0) - origin);
    return (glyph?.graphemeClusterCodeUnitRange.start ?? start).clamp(start, end - 1);
  }

  int nearestTextGlyph(double x) {
    final glyph = nearestGlyph(x);
    if (glyphText(glyph).trim().isNotEmpty) return glyph;
    final nonSpace = RegExp(r'\S');
    final left = text.lastIndexOf(nonSpace, glyph);
    final right = text.indexOf(nonSpace, glyph);
    if (left < start) return right >= 0 && right < end ? right : glyph;
    if (right >= 0 && right < end &&
        (glyphBox(right).center.dx - x).abs() < (glyphBox(left).center.dx - x).abs()) {
      return right;
    }
    return nearestGlyph(glyphBox(left).center.dx);
  }

  Rect glyphBox(int offset) {
    final glyph = paragraph?.getGlyphInfoAt(offset);
    return glyph?.graphemeClusterLayoutBounds.shift(origin) ?? box;
  }

  String glyphText(int offset) {
    final range = paragraph?.getGlyphInfoAt(offset)?.graphemeClusterCodeUnitRange;
    return range == null || range.end > text.length ? '' : text.substring(range.start, range.end);
  }
}

class BookPage {
  static const spreadGap = 12.0;
  final Size size;
  final double margin;
  final List<BookLine> lines = [];
  BookPage(this.size, this.margin);

  double get rightEdge => size.width - margin;

  Anchor get start => (block: lines.first.block, offset: lines.first.start);

  BookLine nearestLine(Offset point) => lines.reduce((a, b) {
    double distance(BookLine line) => (point.dy - point.dy.clamp(
        line.box.top, line.box.bottom)).abs();
    return distance(a) <= distance(b) ? a : b;
  });
}

class ChapterLayout {
  final List<BookPage> pages = [];
  final List<ui.Paragraph> _paragraphs = [];

  int pageAt(Anchor anchor) {
    final index = pages.indexWhere((p) => p.lines.any((l) => l.contains(anchor)));
    return index < 0 ? 0 : index;
  }

  ChapterLayout(Chapter chapter, Size size, double font, double spacing, Color color,
      {bool spread = false, bool serif = true}) {
    final width = math.min(840.0, size.width * (spread || size.width < 600 ? .87 : .81));
    final left = (size.width - width) / 2;
    final padding = math.min(20.0, size.height * .04);
    final height = size.height - 2 * padding;
    var y = padding;
    pages.add(BookPage(size, left));

    void fit(double requiredHeight) {
      if (y + requiredHeight > height + padding && pages.last.lines.isNotEmpty) {
        pages.add(BookPage(size, left));
        y = padding;
      }
    }

    for (var i = 0; i < chapter.blocks.length; ++i) {
      final block = chapter.blocks[i];
      if (block.image != null) {
        final maxHeight = block.aspect > 2 && chapter.blocks.length > 1
            ? height * .31 : height;
        final h = math.min(maxHeight, width / block.aspect);
        final w = h * block.aspect;
        fit(h);
        final rect = Rect.fromLTWH((size.width - w) / 2, y, w, h);
        pages.last.lines.add(BookLine(i, 0, 1, rect, h, rect.topLeft, null));
        y += h + font * .8;
        continue;
      }
      final heading = block.heading;
      final em = heading ? font * 1.58 : font;
      final text = block.printed;
      final family = serif ? 'NotoSerifSC' : null;
      final builder = ui.ParagraphBuilder(ui.ParagraphStyle(
        fontFamily: family, fontSize: em,
        textAlign: heading ? TextAlign.center : TextAlign.justify,
        height: heading ? 1.55 : spacing, locale: const Locale('zh', 'CN'),
      ))
        ..pushStyle(ui.TextStyle(
          color: color, letterSpacing: heading ? em * .13 : em * .025,
          fontWeight: heading ? FontWeight.w600 : FontWeight.normal,
        ))
        ..addText(text);
      final paragraph = builder.build()..layout(ui.ParagraphConstraints(width: width));
      _paragraphs.add(paragraph);
      final metrics = paragraph.computeLineMetrics();
      var start = 0;
      var top = 0.0;
      for (final line in metrics) {
        fit(line.height);
        final origin = Offset(left, y - top);
        final range = paragraph.getLineBoundary(TextPosition(offset: start));
        final end = line.lineNumber == metrics.length - 1 ? text.length : range.end;
        final rect = Rect.fromLTWH(left + line.left, y, line.width, line.height);
        pages.last.lines.add(BookLine(i, start, end, rect, em, origin, paragraph, text, family));
        start = end;
        top += line.height;
        y += line.height;
      }
      y += font * (heading ? .66 : .59);
    }
  }

  void dispose() {
    for (final paragraph in _paragraphs) {
      paragraph.dispose();
    }
  }
}

class PrintedPage extends StatelessWidget {
  const PrintedPage(this.chapter, this.page, this.paper, {super.key});
  final Chapter chapter;
  final BookPage page;
  final Color paper;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: Stack(fit: StackFit.expand, children: [
        CustomPaint(painter: _TextPainter(page)),
        for (final line in page.lines)
          if (line.paragraph == null)
            Positioned.fromRect(
              rect: line.box,
              child: Image.memory(chapter.blocks[line.block].image!,
                cacheWidth: (line.box.width * MediaQuery.devicePixelRatioOf(context)).ceil().clamp(1, 2200),
                color: paper.computeLuminance() > .5 ? paper : null,
                colorBlendMode: BlendMode.modulate,
                errorBuilder: (_, _, _) => const Center(child: Icon(Icons.broken_image_outlined)),
              ),
            ),
      ]),
    );
  }
}

class _TextPainter extends CustomPainter {
  final BookPage page;
  _TextPainter(this.page);

  @override
  void paint(Canvas canvas, Size size) {
    // Paint each paragraph once, clipping at line boundaries on page breaks.
    for (var i = 0; i < page.lines.length; i++) {
      final line = page.lines[i];
      if (line.paragraph == null) continue;
      while (i + 1 < page.lines.length && page.lines[i + 1].block == line.block) {
        i++;
      }
      canvas.save();
      canvas.clipRect(Rect.fromLTRB(0, line.box.top, size.width, page.lines[i].box.bottom));
      canvas.drawParagraph(line.paragraph!, line.origin);
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_TextPainter oldDelegate) => page != oldDelegate.page;
}
