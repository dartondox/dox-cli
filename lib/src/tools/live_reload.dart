import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:vm_service/vm_service.dart';

/// Puts a change live with no restart of the server process.
///
/// It needs a dox_core with `LiveServer`. The server then has two isolate
/// groups: one serves and the other one waits. A change is loaded only in
/// the group that waits. That group runs `main()` again in a new isolate,
/// and when it serves, the other group stops. So the server that runs
/// never sees code that does not compile or does not start.
class LiveReload {
  LiveReload(this.vm);

  final VmService vm;

  /// The service extensions of `LiveServer` in dox_core.
  static const String _start = 'ext.dox.live.start';
  static const String _stop = 'ext.dox.live.stop';
  static const String _state = 'ext.dox.live.state';

  /// The most time for `main()` of the app to start the server.
  static const Duration _startLimit = Duration(seconds: 30);

  /// `LiveServer` kills an app that does not stop in 5 seconds.
  static const Duration _stopLimit = Duration(seconds: 8);

  /// The second isolate group starts after the server is up, and dox_core
  /// replaces a group after some reloads. A save right then waits this long
  /// for the new one.
  static const Duration _groupLimit = Duration(seconds: 5);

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

Future<void> main(List<String> args) => LiveServer.run(app.main, args);
''';

  /// True when the dox_core that the project [root] uses has `LiveServer`.
  static bool hasLiveServer(String root) {
    File? config = _packageConfig(root);
    if (config == null) return false;
    try {
      Map<String, dynamic> json =
          jsonDecode(config.readAsStringSync()) as Map<String, dynamic>;
      for (Object? item in json['packages'] as List<dynamic>) {
        Map<String, dynamic> package = item as Map<String, dynamic>;
        if (package['name'] != 'dox_core') continue;
        // the two paths may end with a `/` or not
        Uri folder = config.uri.resolve('${package['rootUri']}/');
        Uri lib = folder.resolve('${package['packageUri'] ?? 'lib'}/');
        return File.fromUri(
          lib.resolve('isolate/live_server.dart').normalizePath(),
        ).existsSync();
      }
    } on Object {
      // no package config that dox can read: start the server as before
    }
    return false;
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

  /// The isolate groups with a `LiveServer`.
  Future<List<LiveGroup>> groups() async {
    List<LiveGroup> found = <LiveGroup>[];
    VM info = await vm.getVM();
    for (IsolateGroupRef ref in info.isolateGroups ?? <IsolateGroupRef>[]) {
      try {
        LiveGroup? group = await _group(await vm.getIsolateGroup(ref.id!));
        if (group != null) found.add(group);
      } on SentinelException {
        // it just ended
      }
    }
    return found;
  }

  Future<LiveGroup?> _group(IsolateGroup group) async {
    List<IsolateRef> isolates = group.isolates ?? <IsolateRef>[];
    for (IsolateRef ref in isolates) {
      Isolate isolate = await vm.getIsolate(ref.id!);
      if (!(isolate.extensionRPCs?.contains(_state) ?? false)) continue;
      Response answer = await vm.callServiceExtension(
        _state,
        isolateId: ref.id!,
      );
      return LiveGroup(ref.id!, '${answer.json?['state']}', <String>[
        for (IsolateRef other in isolates)
          if (other.id != ref.id) other.id!,
      ]);
    }
    return null;
  }

  /// The group that serves and the one that waits, or null when the
  /// second one does not come.
  Future<({LiveGroup serves, LiveGroup waits})?> pair() async {
    Stopwatch watch = Stopwatch()..start();
    while (watch.elapsed < _groupLimit) {
      LiveGroup? serves;
      LiveGroup? waits;
      for (LiveGroup group in await groups()) {
        if (group.state == 'serves') serves = group;
        if (group.state == 'waits') waits = group;
      }
      if (serves != null && waits != null) {
        return (serves: serves, waits: waits);
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    return null;
  }

  /// Starts the app in [group] on the new code. Gives the error when it
  /// does not start; then nothing of it is left.
  Future<String?> start(LiveGroup group) async {
    Response answer = await vm
        .callServiceExtension(_start, isolateId: group.supervisor)
        .timeout(_startLimit);
    String? error = answer.json?['error'] as String?;
    if (error != null) await _killRest(group);
    return error;
  }

  /// Stops the app in [group]: open requests end, providers shut down.
  /// True when nothing of the app is left.
  Future<bool> stop(LiveGroup group) async {
    try {
      await vm
          .callServiceExtension(_stop, isolateId: group.supervisor)
          .timeout(_stopLimit);
      await _killRest(group);
      return true;
    } on Object {
      return false;
    }
  }

  /// Kills the isolates that the app left behind in [group], for example
  /// one that the app started itself, or one with a request that hangs.
  Future<void> _killRest(LiveGroup group) async {
    for (LiveGroup now in await groups()) {
      if (now.supervisor != group.supervisor) continue;
      for (String isolateId in now.others) {
        try {
          await vm.kill(isolateId);
        } on Object {
          // it just ended
        }
      }
    }
  }
}

/// An isolate group with a `LiveServer`.
class LiveGroup {
  const LiveGroup(this.supervisor, this.state, this.others);

  /// The isolate with the `LiveServer`. It never runs app code.
  final String supervisor;

  /// `serves`, `waits` or `retired`
  final String state;

  /// The isolates of the app. Empty in the group that waits.
  final List<String> others;
}
