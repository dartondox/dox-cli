import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:vm_service/vm_service.dart';

/// Puts a change live with no restart of the server process.
///
/// It needs a dox_core with `LiveServer`. The resident compiler of `dox
/// serve` compiles the app to a kernel file. The server process starts
/// that file next to the app that runs, in an isolate group of its own.
/// When it serves, the old app stops. So the server that runs never sees
/// code that does not compile or does not start.
class LiveReload {
  LiveReload(this.vm, this.supervisor, this._before);

  final VmService vm;

  /// The isolate with the `LiveServer`. It never runs app code.
  final String supervisor;

  /// The isolate groups that ran before [start].
  final Set<String> _before;

  /// The service extensions of `LiveServer` in dox_core.
  static const String _start = 'ext.dox.live.start';
  static const String _stop = 'ext.dox.live.stop';
  static const String _cancel = 'ext.dox.live.cancel';

  /// `LiveServer` kills an app that does not stop in 7 seconds.
  static const Duration _stopLimit = Duration(seconds: 10);

  /// The VM service is up a bit before the `LiveServer`.
  static const Duration _findLimit = Duration(seconds: 5);

  /// The file that `dox serve` starts, in the project [root]. It runs
  /// `bin/server.dart` in the `LiveServer` of dox_core. Null when the
  /// dox_core of the project has no `LiveServer`: then `bin/server.dart`
  /// itself is started.
  static String? writeEntry(String root) {
    // the native server can not share a port between two apps there
    if (Platform.isWindows || !hasLiveServer(root)) return null;
    File entry = File(path.join(root, '.dart_tool', 'dox', 'serve.dart'));
    entry.parent.createSync(recursive: true);
    entry.writeAsStringSync(_entry);
    return path.relative(entry.path, from: root);
  }

  static const String _entry = '''
// Written by `dox serve`. Do not edit.
import 'package:dox_core/isolate/live_server.dart';

import '../../bin/server.dart' as app;

Future<void> main(List<String> args, [Object? message]) {
  return LiveServer.run(app.main, args, message);
}
''';

  /// True when the dox_core that the project [root] uses has `LiveServer`.
  static bool hasLiveServer(String root) {
    return coreHas(root, 'isolate/live_server.dart') ?? false;
  }

  /// True when the dox_core that the project [root] uses has [file] in its
  /// `lib/`. Null when there is no package config that dox can read.
  static bool? coreHas(String root, String file) {
    File? config = _packageConfig(root);
    if (config == null) return null;
    try {
      Map<String, dynamic> json =
          jsonDecode(config.readAsStringSync()) as Map<String, dynamic>;
      for (Object? item in json['packages'] as List<dynamic>) {
        Map<String, dynamic> package = item as Map<String, dynamic>;
        if (package['name'] != 'dox_core') continue;
        // the two paths may end with a `/` or not
        Uri folder = config.uri.resolve('${package['rootUri']}/');
        Uri lib = folder.resolve('${package['packageUri'] ?? 'lib'}/');
        return File.fromUri(lib.resolve(file).normalizePath()).existsSync();
      }
      return false;
    } on Object {
      return null;
    }
  }

  /// When `dart pub get` last changed the packages of the project [root].
  static DateTime? packagesDate(String root) {
    return _packageConfig(root)?.lastModifiedSync();
  }

  /// The package config of [root]. In a pub workspace it is in a folder
  /// above it.
  static File? _packageConfig(String root) {
    Directory folder = Directory(root).absolute;
    while (true) {
      File file = File(
        path.join(folder.path, '.dart_tool', 'package_config.json'),
      );
      if (file.existsSync()) return file;
      if (folder.parent.path == folder.path) return null;
      folder = folder.parent;
    }
  }

  /// The `LiveServer` behind [vm], or null when there is none.
  static Future<LiveReload?> find(VmService vm) async {
    Stopwatch watch = Stopwatch()..start();
    while (watch.elapsed < _findLimit) {
      VM info = await vm.getVM();
      for (IsolateRef ref in info.isolates ?? <IsolateRef>[]) {
        if (await _isSupervisor(vm, ref.id!)) {
          return LiveReload(vm, ref.id!, <String>{
            for (IsolateGroupRef group
                in info.isolateGroups ?? <IsolateGroupRef>[])
              group.id!,
          });
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    return null;
  }

  static Future<bool> _isSupervisor(VmService vm, String isolateId) async {
    try {
      Isolate isolate = await vm.getIsolate(isolateId);
      return isolate.extensionRPCs?.contains(_start) ?? false;
    } on SentinelException {
      // it just ended
      return false;
    }
  }

  /// Starts the app from [kernel]. Gives the error when it does not serve;
  /// then nothing of it is left. An app can need minutes to start, so this
  /// has no time limit: [cancel] ends it.
  Future<String?> start(File kernel) async {
    Response answer = await vm.callServiceExtension(
      _start,
      isolateId: supervisor,
      args: <String, String>{'kernel': kernel.absolute.path},
    );
    String? error = answer.json?['error'] as String?;
    if (error != null) await _killRest(old: false);
    return error;
  }

  /// Stops the app of a [start] that still waits. That call then gives an
  /// error.
  Future<void> cancel() async {
    try {
      await vm.callServiceExtension(_cancel, isolateId: supervisor);
    } on Object {
      // the server is gone, and the start with it
    }
  }

  /// The last [stopOld]. An app of an earlier reload can still end its open
  /// requests when the next one stops.
  static Future<bool> _lastStop = Future<bool>.value(true);

  /// Stops the app that ran before [start]: open requests end, providers
  /// shut down. False when it hangs. True when it is gone, also with the
  /// whole server.
  Future<bool> stopOld() {
    return _lastStop = _stopAfter(_lastStop);
  }

  Future<bool> _stopAfter(Future<bool> earlier) async {
    try {
      await vm
          .callServiceExtension(_stop, isolateId: supervisor)
          .timeout(_stopLimit);
      // `_before` has the group of the earlier app too
      await earlier;
      await _killRest(old: true);
      return true;
    } on TimeoutException {
      return false;
    } on Object {
      return true;
    }
  }

  /// Kills the isolates that an app left behind, for example one that the
  /// app started itself, or one with a request that hangs: those of the
  /// [old] app, or those of the new one.
  Future<void> _killRest({required bool old}) async {
    VM info = await vm.getVM();
    for (IsolateGroupRef ref in info.isolateGroups ?? <IsolateGroupRef>[]) {
      if (_before.contains(ref.id) != old) continue;
      try {
        IsolateGroup group = await vm.getIsolateGroup(ref.id!);
        for (IsolateRef isolate in group.isolates ?? <IsolateRef>[]) {
          if (isolate.id != supervisor) await vm.kill(isolate.id!);
        }
      } on Object {
        // it just ended
      }
    }
  }
}

/// Tells the server to let new requests wait until a change is live. It keeps
/// one connection open, so a request that comes just after a save waits too.
class LiveHold {
  LiveHold(this._connect);

  final Future<VmService> Function(String uri) _connect;
  String? _uri;
  Future<LiveReload>? _live;

  void open(String uri) {
    _uri = uri;
    _live = null;
    _connected(uri).ignore();
  }

  /// The connection to the server. A lost one opens again on the next save.
  Future<LiveReload> _connected(String uri) {
    Future<LiveReload>? open = _live;
    if (open != null) return open;
    Future<LiveReload> found = _live = _find(uri);
    void lost(Object? _) {
      if (identical(_live, found)) _live = null;
    }

    found.then((LiveReload live) => live.vm.onDone.then(lost), onError: lost);
    return found;
  }

  Future<LiveReload> _find(String uri) async {
    VmService vm = await _connect(uri);
    LiveReload? live = await LiveReload.find(vm);
    if (live != null) return live;
    await vm.dispose();
    throw StateError('no LiveServer');
  }

  void hold() => unawaited(_call('hold'));
  void release() => unawaited(_call('release'));

  Future<void> _call(String command) async {
    String? uri = _uri;
    if (uri == null) return;
    try {
      LiveReload live = await _connected(uri);
      await live.vm.callServiceExtension(
        'ext.dox.live.$command',
        isolateId: live.supervisor,
      );
    } on Object {
      // an older dox_core, or the server is gone
    }
  }
}

/// The resident compiler that `dox serve` starts the server with. It keeps
/// the compiled app in memory, so it only compiles the changed files.
class LiveCompiler {
  LiveCompiler(this.infoFile, this.root);

  /// The file where the compiler writes its address.
  final String infoFile;

  /// The project folder.
  final String root;

  static const Duration _limit = Duration(seconds: 30);

  /// Compiles [entry] to [kernel], with the options of the `dart run` that
  /// started the server. Gives what the compiler prints when the code does
  /// not compile, or null. Throws when the compiler does not answer.
  Future<String?> compile(String entry, File kernel) async {
    RegExpMatch? address = RegExp(r'address:(\S+).*?port:(\d+)')
        .firstMatch(File(infoFile).readAsStringSync());
    if (address == null) throw StateError('no resident compiler');
    Socket socket = await Socket.connect(
      address.group(1)!,
      int.parse(address.group(2)!),
    );
    try {
      socket.writeln(
        jsonEncode(<String, Object?>{
          'command': 'compile',
          'executable': path.join(root, entry),
          'output-dill': kernel.absolute.path,
          'useCachedCompilerOptionsAsBase': true,
        }),
      );
      Map<String, dynamic> answer = await _answer(socket).timeout(_limit);
      if (answer['success'] == true) return null;
      List<dynamic>? lines = answer['compilerOutputLines'] as List<dynamic>?;
      // no lines: the compiler did not understand the request
      if (lines == null || lines.isEmpty) throw StateError('$answer');
      return lines.join('\n').replaceAll('$root${path.separator}', '');
    } finally {
      socket.destroy();
    }
  }

  /// The compiler sends one JSON object. A long one comes in parts.
  Future<Map<String, dynamic>> _answer(Socket socket) async {
    String text = '';
    await for (String part in utf8.decoder.bind(socket)) {
      text += part;
      try {
        return jsonDecode(text) as Map<String, dynamic>;
      } on FormatException {
        // the rest comes in the next part
      }
    }
    throw StateError('the resident compiler closed the connection');
  }
}
