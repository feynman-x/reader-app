import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'library.dart';
import 'reader.dart';
import 'tools.dart';

void main() {
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(['Noto Serif SC'], await rootBundle.loadString('assets/OFL.txt'));
  });
  runApp(const InkReader());
}

class InkReader extends StatelessWidget {
  const InkReader({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '页间',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: jade, primary: jade, surface: papers[0]),
        scaffoldBackgroundColor: papers[0],
        splashFactory: NoSplash.splashFactory,
      ),
      home: const Shelf(),
    );
  }
}

class Shelf extends StatefulWidget {
  const Shelf({super.key});
  @override
  State<Shelf> createState() => _ShelfState();
}

class _ShelfState extends State<Shelf> {
  Library? _library;
  List<Entry> _entries = [];
  bool _busy = true;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      final library = _library = await Library.open();
      final last = await library.lastBook();
      if (last.isNotEmpty) return _open(last, initial: true);
      await _reload();
    } catch (_) {
      _message('无法打开本地书架');
    }
  }

  void _message(String text) {
    if (!mounted) return;
    setState(() => _busy = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _reload() async {
    final entries = await _library!.shelf();
    if (mounted) {
      setState(() {
        _entries = entries;
        _busy = false;
      });
    }
  }

  Future<void> _open(String? id, {bool initial = false}) async {
    if (!initial && _busy) return;
    setState(() => _busy = true);
    try {
      Uint8List? bytes;
      if (id == null) {
        final file = await openFile(acceptedTypeGroups: const [
          XTypeGroup(label: 'EPUB', extensions: ['epub'], mimeTypes: ['application/epub+zip'],
              uniformTypeIdentifiers: ['org.idpf.epub-container']),
        ]);
        if (file == null) {
          if (mounted) setState(() => _busy = false);
          return;
        }
        bytes = await file.readAsBytes();
      }
      final reading = await _library!.read(id: id, importedBytes: bytes);
      if (!mounted) return;
      setState(() => _busy = false);
      await Navigator.of(context).push<void>(MaterialPageRoute(
          builder: (_) => Reader(reading), settings: const RouteSettings(name: '/reader')));
      await _library!.remember('');
      await _reload();
    } catch (error) {
      debugPrint('EPUB open failed: $error');
      _message(error is FormatException ? error.message : '无法打开这本书，请选择未加密的 EPUB 文件');
      await _reload();
    }
  }

  Future<void> _delete(Entry entry) async {
    if (_busy) return;
    final selected = await showModalBottomSheet<bool>(
      context: context,
      useSafeArea: true,
      builder: (context) => SafeArea(child: ListTile(
        leading: const Icon(Icons.delete_outline),
        title: const Text('删除书籍'),
        textColor: Theme.of(context).colorScheme.error,
        iconColor: Theme.of(context).colorScheme.error,
        onTap: () => Navigator.pop(context, true),
      )),
    );
    if (selected != true || !mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text('删除《${entry.title}》？'),
        content: const Text('将永久删除本地副本、阅读进度和手写批注。原始 EPUB 和已导出的文件会保留。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(context, true),
              style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
              child: const Text('删除')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await _library!.deleteBook(entry.id);
      if (mounted) {
        setState(() {
          _entries.remove(entry);
          _busy = false;
        });
      }
    } catch (_) {
      _message('无法删除这本书');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(child: Center(child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1040),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: MediaQuery.sizeOf(context).width < 600 ? 22 : 48),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const SizedBox(height: 36),
            Row(children: [
              const Icon(Icons.auto_stories_outlined, color: jade),
              const SizedBox(width: 10),
              const Text('页间', style: TextStyle(color: jade, fontWeight: FontWeight.bold,
                  fontSize: 19, letterSpacing: 3, fontFamily: 'NotoSerifSC')),
              const Spacer(),
              FilledButton.icon(onPressed: _busy ? null : () => _open(null),
                icon: const Icon(Icons.add_rounded, size: 20), label: const Text('导入 EPUB')),
            ]),
            const SizedBox(height: 36),
            const Text('我的书架', style: TextStyle(fontSize: 30,
                fontFamily: 'NotoSerifSC', fontWeight: FontWeight.bold)),
            const SizedBox(height: 24),
            Expanded(child: _busy ? const Center(child: CircularProgressIndicator())
                : GridView.builder(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 220, crossAxisSpacing: 28, mainAxisSpacing: 30,
                        childAspectRatio: .545),
                    itemCount: _entries.length,
                    itemBuilder: (_, index) {
                      final entry = _entries[index];
                      return InkWell(
                        onTap: () => _open(entry.id),
                        onLongPress: () => _delete(entry),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Expanded(child: _Cover(entry)),
                          const SizedBox(height: 14),
                          Text(entry.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                          const SizedBox(height: 5),
                          Text(entry.section.isEmpty ? entry.author :
                              '${(entry.progress * 100).round()}%  ·  ${entry.section}',
                              maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: Color(0xff78807a), fontSize: 13)),
                        ]),
                      );
                    },
                  )),
          ]),
        ),
      ))),
    );
  }
}

class _Cover extends StatelessWidget {
  final Entry entry;
  const _Cover(this.entry);
  @override
  Widget build(BuildContext context) {
    final sample = entry.id == Library.sampleId;
    final title = Padding(padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Text(entry.title, maxLines: 3, textAlign: TextAlign.center, overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontFamily: 'NotoSerifSC', color: jade,
              fontWeight: FontWeight.bold, fontSize: 24, letterSpacing: 2)));
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: const BoxDecoration(
        color: Color(0xffeff2ec),
        borderRadius: BorderRadius.horizontal(left: Radius.circular(3), right: Radius.circular(8)),
        boxShadow: [BoxShadow(color: Color(0x2312221d), offset: Offset(1, 6), blurRadius: 12)],
      ),
      child: Stack(fit: StackFit.expand, children: [
        if (sample || entry.cover == null)
          Column(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
            title,
            if (entry.cover != null)
              Image.file(entry.cover!, fit: BoxFit.fitWidth, color: const Color(0xffeff2ec),
                  colorBlendMode: BlendMode.modulate),
            Text(entry.author, maxLines: 1, style: const TextStyle(color: jade, fontSize: 12)),
          ])
        else
          Image.file(entry.cover!, fit: BoxFit.cover, cacheWidth: 512,
              errorBuilder: (_, _, _) => Center(child: title)),
        const Positioned(top: 0, left: 5, bottom: 0, width: 1,
            child: ColoredBox(color: Color(0x25000000))),
      ]),
    );
  }
}
