import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_file_dialog/flutter_file_dialog.dart';

import 'epub.dart';
import 'ink.dart';
import 'layout.dart';
import 'library.dart';
import 'tools.dart';
import 'writing_surface.dart';

class Reader extends StatefulWidget {
  final Reading reading;
  const Reader(this.reading, {super.key});
  @override
  State<Reader> createState() => _ReaderState();
}

class _ReaderState extends State<Reader> {
  Reading get reading => widget.reading;
  Chapter get chapter => reading.book.chapters[reading.chapter];
  List<Stroke> get strokes => reading.notes[reading.chapter] ?? const [];
  final brush = Brush();
  final undo = <List<Stroke>>[], redo = <List<Stroke>>[];
  final _inkRevision = ValueNotifier(0);
  bool focus = false, hidden = false, _lastPage = false;
  bool get night => reading.paper == papers.length - 1;
  Color get foreground => night ? const Color(0xffe4e6df) : const Color(0xff242e2a);
  Color get accent => night ? const Color(0xff98ceba) : jade;
  Color get muted => night ? const Color(0xffa6b1aa) : const Color(0xff717c74);
  ChapterLayout? _layout;
  Object? _layoutKey;
  int _index = 0;
  int _columns = 1;
  int get _end => math.min(_index + _columns, _layout!.pages.length);
  int _firstPage(int index) => index - index % _columns;
  static const _controlTimeout = Duration(milliseconds: 2500);
  Timer? _inkTimer, _barTimer, _headerTimer;
  bool _barsVisible = true;
  bool _collapsed = false;
  final _pointers = <int>{};
  late final AppLifecycleListener _lifecycle;

  void _scheduleHide() {
    _headerTimer?.cancel();
    if (!_barsVisible) return;
    _headerTimer = Timer(_controlTimeout, () => setState(() => _barsVisible = false));
  }

  void _toggleControls() {
    final wasFocused = focus;
    setState(() {
      focus = _barsVisible;
      _barsVisible = !_barsVisible;
    });
    _scheduleHide();
    if (focus != wasFocused) _scheduleCollapse();
  }

  void _holdToolbar(PointerDownEvent event) {
    _pointers.add(event.pointer);
    _barTimer?.cancel();
  }

  void _scheduleCollapse() {
    _barTimer?.cancel();
    if (_collapsed || hidden || focus || _pointers.isNotEmpty) return;
    _barTimer = Timer(_controlTimeout, () => setState(() => _collapsed = true));
  }

  void _release(PointerEvent event) {
    if (_pointers.remove(event.pointer)) _scheduleCollapse();
  }

  @override
  void initState() {
    super.initState();
    _scheduleHide();
    _scheduleCollapse();
    _lifecycle = AppLifecycleListener(onPause: _flush);
    _flush();
  }

  void _flush() {
    _inkTimer?.cancel();
    _save(reading.flushInk());
  }

  @override
  void dispose() {
    _barTimer?.cancel();
    _headerTimer?.cancel();
    _lifecycle.dispose();
    _inkRevision.dispose();
    _flush();
    _layout?.dispose();
    super.dispose();
  }

  void _save(Future<void> task) {
    task.catchError((Object error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('保存失败，请检查可用存储空间')));
    });
  }

  void _savePosition() {
    _save(reading.savePosition());
  }

  void _edit(List<Stroke> value, {bool history = false}) {
    final controlsChanged = history || hidden || undo.isEmpty || redo.isNotEmpty;
    if (!history) {
      undo.add(strokes);
      if (undo.length > 80) undo.removeAt(0);
      redo.clear();
    }
    // Keep the edited character in view when the next layout changes pagination.
    final edited = value.length > strokes.length ? value.last : value.length == strokes.length
        ? value.indexed.where((s) => s.$2 != strokes[s.$1]).firstOrNull?.$2 : null;
    if (edited != null && _firstPage(_layout!.pageAt(edited.anchor)) == _index) {
      reading.anchor = edited.anchor;
    }
    reading.notes[reading.chapter] = value;
    if (controlsChanged) {
      setState(() => hidden = false);
    } else {
      _inkRevision.value++;
    }
    _save(reading.saveInk());
    _inkTimer?.cancel();
    _inkTimer = Timer(const Duration(seconds: 3), _flush);
    _savePosition();
  }

  void _go(int number, {Anchor anchor = beginning, bool last = false}) {
    if (number < 0 || number >= reading.book.chapters.length) return;
    if (number != reading.chapter) {
      undo.clear();
      redo.clear();
    }
    setState(() {
      reading.chapter = number;
      reading.anchor = anchor;
      _lastPage = last;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _savePosition(); });
  }

  void _turn(int direction) {
    final next = _index + direction * _columns;
    final pages = _layout!.pages;
    if (next < 0 || next >= pages.length) {
      _go(reading.chapter + direction, last: next < 0);
    } else {
      _go(reading.chapter, anchor: pages[next].start);
    }
  }

  Future<void> _export() async {
    _inkTimer?.cancel();
    final file = await reading.exportCopy();
    if (!mounted) return;
    final title = reading.book.title.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_');
    final name = String.fromCharCodes(title.runes.take(54));
    final saved = await FlutterFileDialog.saveFile(params: SaveFileDialogParams(
      sourceFilePath: file.path, fileName: '$name（页间）.epub',
      mimeTypesFilter: const ['application/epub+zip'],
    ));
    if (saved != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已导出 EPUB 副本')));
    }
  }

  void _openList(BuildContext context, bool annotations) {
    var exporting = false;
    final notes = <(int, Stroke)>[];
    if (annotations) {
      for (var i = 0; i < reading.book.chapters.length; ++i) {
        final grouped = <Anchor, Stroke>{};
        for (final stroke in reading.notes[i] ?? <Stroke>[]) {
          grouped[stroke.anchor] = stroke;
        }
        final sorted = grouped.values.toList()..sort((a, b) =>
            a.anchor.block == b.anchor.block ? a.anchor.offset.compareTo(b.anchor.offset)
                : a.anchor.block.compareTo(b.anchor.block));
        notes.addAll(sorted.map((s) => (i, s)));
      }
    }
    showModalBottomSheet<void>(
      context: context, isScrollControlled: true, showDragHandle: true,
      builder: (ctx) => SafeArea(child: SizedBox(
        height: MediaQuery.sizeOf(ctx).height * .63,
        child: Column(children: [
          Padding(padding: const EdgeInsets.fromLTRB(24, 0, 24, 18),
            child: Row(children: [
              Text(annotations ? '手写批注' : '目录',
                  style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
              const Spacer(),
              Text(annotations ? '${notes.length} 处' : '共 ${reading.book.chapters.length} 节',
                  style: TextStyle(color: muted)),
            ])),
          if (annotations && notes.isEmpty)
            Expanded(child: Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.draw_outlined, size: 38, color: accent),
              const SizedBox(height: 18),
              const Text('用手写笔直接在书页上书写', style: TextStyle(fontSize: 17)),
              const SizedBox(height: 6),
              Text('手指左右滑动翻页，轻点中央隐藏工具栏', style: TextStyle(color: muted)),
            ])))
          else
            Expanded(child: ListView.builder(
              itemCount: annotations ? notes.length : reading.book.chapters.length,
              itemBuilder: (_, i) {
                final index = annotations ? notes[i].$1 : i;
                final stroke = annotations ? notes[i].$2 : null;
                final item = reading.book.chapters[index];
                final selected = !annotations && index == reading.chapter;
                var excerpt = '';
                if (stroke != null) {
                  final block = item.blocks[stroke.anchor.block];
                  excerpt = block.image != null ? '插图' : block.printed;
                  final start = math.max(0, stroke.anchor.offset - 12);
                  if (start > 0 && start < excerpt.length) excerpt = '…${excerpt.substring(start)}';
                  excerpt = excerpt.trim();
                }
                return ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 3),
                  leading: stroke != null ? Icon(Icons.draw_outlined, color: stroke.color) :
                      Text('${i + 1}'.padLeft(2, '0'), style: TextStyle(color: selected ? accent : muted)),
                  title: Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: selected ? accent : foreground, fontSize: 17)),
                  subtitle: annotations ? Text(excerpt, maxLines: 2, overflow: TextOverflow.ellipsis) : null,
                  trailing: selected ? Icon(Icons.bookmark_rounded, color: accent, size: 19) : null,
                  onTap: () {
                    Navigator.pop(ctx);
                    if (annotations && hidden) {
                      hidden = false;
                      _scheduleCollapse();
                    }
                    _go(index, anchor: stroke?.anchor ?? beginning);
                  },
                );
              },
            )),
          if (annotations)
            Padding(padding: const EdgeInsets.fromLTRB(24, 12, 24, 18),
              child: StatefulBuilder(builder: (buttonContext, update) => FilledButton.icon(
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                icon: const Icon(Icons.ios_share_rounded, size: 20),
                label: Text(exporting ? '正在准备副本…' :
                    notes.isEmpty ? '导出 EPUB 副本' : '导出带批注的 EPUB'),
                onPressed: exporting ? null : () async {
                  update(() => exporting = true);
                  try {
                    await _export();
                  } catch (error) {
                    if (mounted) {
                      ScaffoldMessenger.of(this.context).showSnackBar(SnackBar(content: Text(
                          error is FormatException ? error.message : '导出失败，请检查存储空间和保存位置')));
                    }
                  } finally {
                    if (buttonContext.mounted && ModalRoute.of(buttonContext)?.isCurrent == true) {
                      Navigator.pop(buttonContext);
                    }
                  }
                },
              ))),
        ]),
      )),
    );
  }

  void _settings(BuildContext context) {
    showModalBottomSheet<void>(
      context: context, showDragHandle: true, isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(builder: (_, update) {
        void change(VoidCallback action) {
          setState(action);
          update(() {});
          WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _savePosition(); });
        }
        return SafeArea(child: SingleChildScrollView(child: Padding(
          padding: const EdgeInsets.fromLTRB(28, 0, 28, 30),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('阅读设置', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
              const SizedBox(height: 18),
              Row(children: [
                const Text('字体'), const SizedBox(width: 26),
                for (final option in {true: '宋体', false: '黑体'}.entries)
                  Expanded(child: Padding(padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: ChoiceChip(showCheckmark: false, label: Center(child: Text(option.value)),
                        selected: reading.serif == option.key, labelPadding: EdgeInsets.zero,
                        onSelected: (_) => change(() => reading.serif = option.key)))),
              ]),
              const SizedBox(height: 10),
              Row(children: [
                const Text('字号'), const SizedBox(width: 18),
                IconButton(tooltip: '缩小字号', icon: const Icon(Icons.remove),
                    onPressed: reading.font <= 15 ? null : () => change(() => reading.font--)),
                Expanded(child: Slider(value: reading.font, min: 15, max: 34, divisions: 19,
                    onChanged: (v) => change(() => reading.font = v.roundToDouble()))),
                IconButton(tooltip: '放大字号', icon: const Icon(Icons.add),
                    onPressed: reading.font >= 34 ? null : () => change(() => reading.font++)),
                SizedBox(width: 26, child: Text('${reading.font.round()}', textAlign: TextAlign.right)),
              ]),
              const SizedBox(height: 10),
              Row(children: [
                const Text('行距'), const SizedBox(width: 26),
                for (final option in {1.55: '紧凑', 1.9: '适中', 2.25: '宽松'}.entries)
                  Expanded(child: Padding(padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: ChoiceChip(showCheckmark: false, label: Center(child: Text(option.value)),
                        selected: reading.spacing == option.key, labelPadding: EdgeInsets.zero,
                        onSelected: (_) => change(() => reading.spacing = option.key)))),
              ]),
              const SizedBox(height: 20),
              Row(children: [
                const Text('纸张'), const SizedBox(width: 24),
                for (var i = 0; i < papers.length; ++i)
                  Expanded(child: Padding(padding: const EdgeInsets.symmetric(horizontal: 5),
                    child: InkWell(onTap: () => change(() => reading.paper = i),
                      child: Container(height: 46, alignment: Alignment.center,
                        decoration: BoxDecoration(color: papers[i], borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: reading.paper == i ? jade : Colors.black12,
                                width: reading.paper == i ? 2 : 1)),
                        child: Text(['素白','暖黄','青绿','夜间'][i],
                          style: TextStyle(color: i == 3 ? Colors.white : Colors.black87))),
                    ))),
              ]),
              const SizedBox(height: 12),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('横屏双页', style: TextStyle(fontSize: 14)),
                value: reading.landscapeSpread,
                onChanged: (enabled) => change(() => reading.landscapeSpread = enabled),
              ),
            ],
          ),
        )));
      }),
    );
  }

  Widget _header(BuildContext context, bool compact) {
    Widget action(IconData icon, String text, VoidCallback onTap) => compact
        ? IconButton(tooltip: text, icon: Icon(icon, size: 22), onPressed: onTap)
        : TextButton.icon(onPressed: onTap, icon: Icon(icon, size: 21), label: Text(text),
            style: TextButton.styleFrom(foregroundColor: foreground));
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: compact ? 5 : 22),
      child: SizedBox(height: compact ? 54 : 68, child: Row(children: [
        action(Icons.arrow_back_ios_new_rounded, '书架', () => Navigator.pop(context)),
        if (!compact) Container(height: 18, width: 1, color: muted.withValues(alpha: .3),
            margin: const EdgeInsets.only(left: 5, right: 18)),
        Expanded(child: Text(reading.book.title, overflow: TextOverflow.ellipsis, maxLines: 1,
            style: TextStyle(fontFamily: 'NotoSerifSC', fontSize: compact ? 16 : 18,
                color: foreground, fontWeight: FontWeight.w600, letterSpacing: 1.2))),
        action(Icons.format_list_bulleted_rounded, '目录', () => _openList(context, false)),
        action(Icons.edit_note_rounded, '批注', () => _openList(context, true)),
        if (!compact) const SizedBox(width: 6),
        IconButton(tooltip: hidden ? '显示批注' : '隐藏批注',
          icon: Icon(hidden ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 22),
          onPressed: () {
            setState(() => hidden = !hidden);
            _scheduleCollapse();
          }),
        IconButton(tooltip: '阅读设置', onPressed: () => _settings(context),
            icon: const Text('Aa', style: TextStyle(fontFamily: 'NotoSerifSC',
                fontWeight: FontWeight.bold, fontSize: 20))),
      ])),
    );
  }

  Widget _footer(bool compact) {
    final count = _layout!.pages.length;
    final current = _end / count;
    final range = _end == _index + 1 ? '$_end' : '${_index + 1}–$_end';
    return Padding(padding: EdgeInsets.symmetric(horizontal: compact ? 18 : 38),
      child: Row(children: [
        ConstrainedBox(constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .24),
          child: Text(chapter.title, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: TextStyle(color: muted, fontSize: 13))),
        const SizedBox(width: 20),
        Expanded(child: LinearProgressIndicator(
          value: current, backgroundColor: muted.withValues(alpha: .16),
          minHeight: 2, color: accent, borderRadius: BorderRadius.circular(2),
        )),
        const SizedBox(width: 8),
        IconButton(tooltip: '上一页', icon: const Icon(Icons.chevron_left_rounded, size: 20),
            onPressed: reading.chapter == 0 && _index == 0 ? null : () => _turn(-1)),
        Text('$range  /  $count', style: TextStyle(color: muted, fontSize: 13)),
        IconButton(tooltip: '下一页', icon: const Icon(Icons.chevron_right_rounded, size: 20),
            onPressed: reading.chapter == reading.book.chapters.length - 1 && _end == count
                ? null : () => _turn(1)),
      ]),
    );
  }

  Widget _toolbar(bool compact, double footer) => Positioned(
    top: compact ? 62 : 76, bottom: footer + 8, left: 10, right: 10,
    child: Listener(onPointerDown: _holdToolbar, child: PenBar(brush,
      position: reading.barPosition, collapsed: _collapsed,
      onMoved: (position) {
        setState(() => reading.barPosition = position);
        _savePosition();
      },
      toggleCollapsed: () {
        setState(() => _collapsed = !_collapsed);
        _scheduleCollapse();
      },
      change: () {
        setState(() {});
        _scheduleCollapse();
      },
      undo: undo.isEmpty ? null : () {
        redo.add(strokes);
        _edit(undo.removeLast(), history: true);
      },
      redo: redo.isEmpty ? null : () {
        undo.add(strokes);
        _edit(redo.removeLast(), history: true);
      },
    )),
  );

  Widget _content(BuildContext context, BoxConstraints constraints) {
    final size = constraints.biggest;
    final compact = size.width < 600;
    const footer = 48.0;
    final spread = reading.landscapeSpread && MediaQuery.orientationOf(context) == Orientation.landscape;
    _columns = spread ? 2 : 1;
    final pageWidth = spread ? (size.width - BookPage.spreadGap) / 2 : size.width;
    final pageSize = Size(pageWidth, size.height);
    final key = (pageSize, spread, reading.serif, reading.font, reading.spacing, foreground, reading.chapter);
    if (key != _layoutKey) {
      _layoutKey = key;
      _layout?.dispose();
      _layout = ChapterLayout(chapter, pageSize, reading.font, reading.spacing, foreground,
          spread: spread, serif: reading.serif);
    }
    final pages = _layout!.pages;
    if (_lastPage) {
      reading.anchor = pages[_firstPage(pages.length - 1)].start;
      _lastPage = false;
    }
    _index = _firstPage(_layout!.pageAt(reading.anchor));
    final visible = pages.sublist(_index, _end);
    Widget bar(Widget child) => IgnorePointer(ignoring: !_barsVisible, child: AnimatedSwitcher(
      duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 200),
      child: _barsVisible ? Material(color: papers[reading.paper], elevation: 3,
          shadowColor: Colors.black26, surfaceTintColor: Colors.transparent, child: child) : null,
    ));
    return Stack(fit: StackFit.expand, children: [
      Row(mainAxisAlignment: MainAxisAlignment.spaceBetween,
          textDirection: TextDirection.ltr, children: [
        for (final page in visible)
          SizedBox(width: pageSize.width, child: PrintedPage(chapter, page, papers[reading.paper])),
      ]),
      if (spread)
        Center(child: VerticalDivider(width: 1, thickness: .8, indent: 18, endIndent: 18,
            color: muted.withValues(alpha: .2))),
      ValueListenableBuilder(
        valueListenable: _inkRevision,
        child: focus || hidden ? null : _toolbar(compact, footer),
        builder: (_, _, toolbar) => WritingSurface(page: visible.first, rightPage: visible.elementAtOrNull(1),
          strokes: strokes, tool: brush.tool, hidden: hidden, night: night,
          barsVisible: _barsVisible, highlightColor: highlights[brush.marker],
          toolbar: toolbar,
          color: brush.color, width: brush.width, onEdit: _edit,
          onFocus: _toggleControls, onTurn: _turn),
      ),
      Positioned(top: 0, left: 0, right: 0, child: bar(_header(context, compact))),
      Positioned(bottom: 0, left: 0, right: 0, height: footer, child: bar(_footer(compact))),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final paper = papers[reading.paper];
    return Theme(
      data: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: jade, primary: accent, surface: paper,
            brightness: night ? Brightness.dark : Brightness.light),
        iconTheme: IconThemeData(color: foreground),
      ),
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: (night ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark).copyWith(
          systemNavigationBarColor: Colors.transparent, statusBarColor: Colors.transparent),
        child: Scaffold(backgroundColor: paper, body: SafeArea(
          child: Listener(
            onPointerDown: (event) {
              if (event.kind == PointerDeviceKind.stylus || event.kind == PointerDeviceKind.invertedStylus) {
                _holdToolbar(event);
              }
            },
            onPointerUp: _release, onPointerCancel: _release,
            child: LayoutBuilder(builder: _content),
          ),
        )),
      ),
    );
  }
}
