import 'dart:io';

// Flutter embeds the registrant URI in the AOT snapshot. Give the compiler and
// the isolate loader the same virtual URI, independent of the checkout path.
Future<void> main(List<String> args) async {
  const define = '-Dflutter.dart_plugin_registrant=';
  final registrant = args.singleWhere((arg) => arg.startsWith(define)).substring(define.length);
  final file = File.fromUri(Uri.parse(registrant));
  const virtual = 'reader-source:///dart_plugin_registrant.dart';
  final bin = File(Platform.resolvedExecutable).parent;
  final compiler = await Process.start(
    bin.uri.resolve(Platform.isWindows ? 'dartaotruntime.exe' : 'dartaotruntime').toFilePath(),
    [
      bin.uri.resolve('snapshots/frontend_server_aot.dart.snapshot').toFilePath(),
      '--filesystem-root', file.parent.path,
      '--filesystem-scheme', 'reader-source',
      for (final arg in args)
        if (arg == registrant) virtual
        else if (arg == '$define$registrant') '$define$virtual'
        else arg,
    ],
    mode: ProcessStartMode.inheritStdio,
  );
  exitCode = await compiler.exitCode;
}
