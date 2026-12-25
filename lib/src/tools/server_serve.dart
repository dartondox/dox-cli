import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dox/src/tools/build_tracker.dart';
import 'package:dox/src/tools/builder_watch.dart';
import 'package:dox/src/tools/file_dates.dart';
import 'package:dox/src/tools/live_reload.dart';
import 'package:path/path.dart' as path;
import 'package:vm_service/utils.dart';
import 'package:vm_service/vm_service.dart';
import 'package:vm_service/vm_service_io.dart';
import 'package:watcher/watcher.dart';

/// The server and build_runner that dox started. They stop with dox, also
/// when only dox gets the signal (eg. `kill <pid>`), not the whole group.
final Set<Process> _children = <Process>{};
bool _watchingSignals = false;

void _track(Process process) {
  // dox is stopping: a server or build_runner that starts now must not stay
  if (_stopping) {
    process.kill();
    return;
  }
  _children.add(process);
  process.exitCode.then((_) => _children.remove(process));
  if (_watchingSignals) return;
  _watchingSignals = true;
  // Windows can not watch SIGTERM and SIGHUP. SIGHUP comes when the
  // terminal window or tab closes.
  for (ProcessSignal signal in <ProcessSignal>[
    ProcessSignal.sigint,
    if (!Platform.isWindows) ProcessSignal.sigterm,
    if (!Platform.isWindows) ProcessSignal.sighup,
  ]) {
    signal.watch().listen(stopChildren);
  }
}

/// The info file of the resident compiler that `dox serve` starts. It lives
/// in this project and has the pid of dox in its name, so dox only stops its
/// own compiler: not the one of another project, and not the one of a
/// second `dox serve` in the same project.
final String _compilerInfoFile = path.join(
  Directory.current.path,
  '.dart_tool',
  'dox',
  'resident_compiler_info_$pid',
);
bool _usesResidentCompiler = false;
bool _stopping = false;

/// Stops the child processes, waits up to 5 seconds for them, then exits.
/// It also stops the resident compiler of `dox serve`, so it does not stay
/// alive in the background.
Future<void> stopChildren([ProcessSignal? signal]) async {
  if (_stopping) {
    // a second Ctrl+C: the user wants out now. Other signals (eg. SIGHUP
    // then SIGTERM when a terminal closes) let the first stop finish.
    if (signal == ProcessSignal.sigint) exit(1);
    return;
  }
  _stopping = true;
  // a child that ignores SIGTERM gets SIGKILL after 5 seconds
  await Future.wait(_children.toList().map(stopProcess));
  if (_usesResidentCompiler) await _stopCompiler(_compilerInfoFile);
  exit(0);
}

/// Stops the resident compiler of [infoFile] and deletes its files.
Future<void> _stopCompiler(String infoFile) async {
  try {
    if (File(infoFile).existsSync()) {
      await Process.run('dart', <String>[
        'compilation-server',
        'shutdown',
        '--resident-compiler-info-file',
        infoFile,
      ]).timeout(const Duration(seconds: 5));
    }
  } catch (_) {
    // dox goes on anyway
  }
  for (String file in <String>[infoFile, '$infoFile.dill']) {
    try {
      File(file).deleteSync();
    } catch (_) {
      // already gone
    }
  }
}

/// Stops the resident compilers of `dox serve` runs that died without
/// cleaning up (eg. SIGKILL or a crash), and deletes their info files.
Future<void> _stopStaleCompilers() async {
  // ponytail: no pid check on Windows, stale files there stay until the
  // next `dart pub get` clears .dart_tool
  if (Platform.isWindows) return;
  Directory dir = Directory(path.dirname(_compilerInfoFile));
  if (!dir.existsSync()) return;
  for (FileSystemEntity file in dir.listSync()) {
    int? owner = int.tryParse(
      path
          .basename(file.path)
          .replaceFirst('resident_compiler_info_', '')
          // the app that a reload just compiled, see [reloadLive]
          .replaceFirst('.dill', ''),
    );
    if (owner == null || owner == pid) continue;
    // kill -0 only checks if the process still runs
    if (Process.runSync('kill', <String>['-0', '$owner']).exitCode == 0) {
      continue;
    }
    await _stopCompiler(path.join(dir.path, 'resident_compiler_info_$owner'));
  }
}

/// Runs the server and restarts it when a .dart file changes.
///
/// With [withBuilder], it also runs `build_runner watch`, but only after the
/// server is up, so the two do not slow down each other at the first start.
/// One save gives one restart: dox waits until build_runner has written the
/// new generated files. When no build starts after a save (the file is not
/// part of the build), the server restarts after a short wait.
///
/// With [hotReload], a change goes live with no restart, see [LiveReload].
/// Only `bin/` and `db/` restart the server. With an older dox_core, only a
/// change in `lib/app/` reloads the changed code in the running server (Dart
/// VM hot reload), and all other files restart it. A change that can not go
/// live this way also restarts the server.
///
/// Code that does not compile never stops a running server: dox compiles it
/// first (with an older dox_core, the VM does in its reload), also before a
/// restart. The old server keeps running until the next save or build gives
/// code that compiles. With a live reload the code must start too.
Future<void> serverServe({
  bool withBuilder = false,
  bool hotReload = true,
}) async {
  String root = Directory.current.path;
  DirectoryWatcher watcher = DirectoryWatcher(root);
  Timer? buildTimeout;
  Process? process;
  bool building = false;
  // the files that changed since the last reload or restart
  Set<String> changed = <String>{};
  // the running server had a live reload
  bool reloaded = false;
  // the VM service of the running server, for hot reload
  String? vmService;
  // the generated files that the running server started with
  Map<String, String> generated = <String, String>{};
  String? compileError;
  // the saves that a build has seen, so their generated files are not old
  BuildTracker builds = BuildTracker(root);
  // the last build failed, and build_runner printed why
  bool buildFailed = false;
  // the compiler reads a saved file again, also one with an old date
  FileDates dates = FileDates();
  // the app opens a port of its own, that the old and the new code can not
  // both have: every change restarts the server
  bool ownPort = false;
  // the new code that already starts for a long time, next to the old one
  LiveReload? starting;
  // the generated files that the reload that runs has read
  Map<String, String>? loading;
  // a newer save replaces the code of the reload that runs
  bool replaced = false;
  // the server that dox itself stops, for a restart
  Process? stopped;
  Timer? timer;
  await _stopStaleCompilers();
  String? liveEntry = hotReload ? LiveReload.writeEntry(root) : null;
  bool live = liveEntry != null;
  // `dart pub get` ran since the server started: `dart run` must build the
  // native code of a new package
  DateTime? packages;
  bool packagesChanged() => live && packages != LiveReload.packagesDate(root);

  // the build must write the generated part of these files first
  bool needsBuild(Iterable<String> files) {
    return live && withBuilder && files.any(builds.isOld);
  }

  late void Function() retry;
  LiveHold hold = LiveHold(_connect);

  void restartForPort() {
    ownPort = true;
    print(
      '\x1B[34m[Dox] The app opens a port that the old and the new code can '
      'not share, so each change restarts the server.\x1B[0m',
    );
  }

  Future<Process> start({Completer<void>? ready}) async {
    vmService = null;
    reloaded = false;
    bool portTaken = false;
    dates.compiling();
    compileError = null;
    generated = readGeneratedFiles(root);
    packages = LiveReload.packagesDate(root);
    Process started = await _startServer(
      entry: liveEntry ?? 'bin/server.dart',
      ready: ready,
      hotReload: hotReload,
      onVmService: (String uri) {
        dates.compiled();
        vmService = uri;
        if (live) hold.open(uri);
      },
      // `--no-reload` has no VM service. ponytail: an app with no logger
      // does not print the line, then each saved file gets a new date
      onServing: dates.compiled,
      onPortTaken: () => portTaken = true,
    );
    // a crashed server has no VM service anymore
    started.exitCode.then((_) async {
      if (!identical(process, started)) return;
      vmService = null;
      // also when the code did not compile
      dates.compiled();
      if (!reloaded || identical(stopped, started)) return;
      // its last lines can come a bit after its end
      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (_stopping || !identical(process, started)) return;
      if (!portTaken) {
        print(
          '\x1B[31m[Dox] The server stopped. The next save starts it '
          'again.\x1B[0m',
        );
        return;
      }
      // the new code served, then opened the port that the old code had
      restartForPort();
      changed.add(path.join('bin', 'server.dart'));
      retry();
    });
    return started;
  }

  void restartAfter(Duration wait) {
    timer?.cancel();
    timer = Timer(wait, () {
      // no build started in that time
      if (wait == _buildStartWait && !building) builds.noBuild();
      retry();
    });
  }

  // reloads or restarts the server for the changed files
  Future<void> apply() async {
    if (_stopping) return;
    // a failed build deletes generated files, and the next good build often
    // writes the same text again: that is no change for the server
    changed.removeWhere((String file) => sameGenerated(file, root, generated));
    List<String> files = changed.toList();
    if (files.isEmpty) return;
    String? uri = vmService;
    Process? server = process;
    bool reload =
        !packagesChanged() &&
        shouldHotReload(
          files,
          hotReload: hotReload && !ownPort,
          hasVmService: uri != null,
          live: live,
        );
    // the restart comes when the build ends. A hot reload does not wait:
    // it runs now, and the generated files of the build come after it.
    if (building && !reload) return;
    // The build that comes ends with another run of this. A file that was
    // saved during a build needs one more build.
    if (needsBuild(files)) {
      if (!building) restartAfter(_buildStartWait);
      return;
    }
    changed.removeAll(files);
    Map<String, String> loaded = readGeneratedFiles(root);
    if (uri != null) {
      Stopwatch watch = Stopwatch()..start();
      // a build can end during the reload: the reload still saw old files
      bool wasBuilt = builds.upToDate;
      dates.compiling();
      replaced = false;
      // a hot reload of the VM does not make the data of these files again
      loading = live ? loaded : null;
      ReloadResult result = liveEntry == null
          ? await reloadServer(uri)
          : await reloadLive(
              uri,
              LiveCompiler(_compilerInfoFile, root),
              liveEntry,
              start: reload,
              isOld: () {
                dates.compiled();
                return withBuilder && builds.anyOld(loaded.keys);
              },
              // a newer save ends this start: only the last code goes live
              onStart: (LiveReload reload) {
                if (replaced) return false;
                starting = reload;
                return true;
              },
              onSlowStart: (LiveReload reload) {
                print(
                  '\x1B[34m[Dox] The new code is still starting, the old '
                  'server keeps running. The next save replaces it.\x1B[0m',
                );
                if (changed.isNotEmpty) retry();
              },
            );
      dates.compiled();
      starting = null;
      loading = null;
      // Ctrl+C ended the reload
      if (_stopping) return;
      if (replaced && result.startError != null) {
        // the next run of this starts the newer code
        changed.addAll(files);
        return;
      }
      if (result.isOld) {
        changed.addAll(files);
        if (!building) restartAfter(_buildStartWait);
        return;
      }
      String? error = result.compileError ?? result.startError;
      if (isPortTaken(result.startError)) {
        restartForPort();
        error = null;
      }
      if (error != null) {
        // keep the files: the next save or build tries again
        changed.addAll(files);
        if (withBuilder && !wasBuilt) {
          // the error may only say that the generated files are old. The
          // end of the build tries again, or this timer when no build comes.
          if (!building) {
            restartAfter(builds.upToDate ? _debounce : _buildStartWait);
          }
          return;
        }
        if (error != compileError) {
          String problem = result.compileError != null
              ? 'does not compile yet'
              : 'did not start';
          print(
            '\x1B[33m[Dox] The new code $problem, the old server '
            'keeps running.\x1B[0m'
            '${buildFailed && isMissingGenerated(error) ? '' : '\n$error'}',
          );
        }
        compileError = error;
        return;
      }
      compileError = null;
      if (result.success && reload) {
        if (live) generated = loaded;
        reloaded = true;
        // the VM may have loaded a new generated file before its file event
        // came. The start text of that file is then no longer what runs.
        generated.removeWhere(
          (String file, _) => !sameGenerated(file, root, generated),
        );
        print(
          '\x1B[34m[Dox] Hot reloaded in '
          '${watch.elapsedMilliseconds}ms\x1B[0m',
        );
        // The old code ends its open requests now. The next save does not
        // wait for that. When it does not stop, only a restart can end it.
        result.oldStopped.then((bool stopped) {
          if (stopped || _stopping || !identical(server, process)) return;
          changed.add(path.join('bin', 'server.dart'));
          retry();
        });
        return;
      }
      if (reload && building) {
        // restart once when the build ends
        changed.addAll(files);
        print(
          '\x1B[33m[Dox] Hot reload failed, restarting after the '
          'build..\x1B[0m',
        );
        return;
      }
      if (reload && !ownPort) {
        print('\x1B[33m[Dox] Hot reload failed, restarting..\x1B[0m');
      }
    }
    Process? old = process;
    // with a live reload a restart is rare, so say why the server is down
    if (live && uri != null && !reload) {
      print('\x1B[34m[Dox] This change needs a restart..\x1B[0m');
    }
    if (old != null) {
      stopped = old;
      await stopProcess(old);
    }
    // Ctrl+C came while the old server stopped: do not start a new one
    if (_stopping) return;
    process = await start();
  }

  // one reload or restart at a time, so there is never a second server
  late SerialRunner runner;
  runner = SerialRunner(() async {
    try {
      await apply();
    } finally {
      // nothing more comes for the last save: the code that runs answers
      if (!building && !runner.isPending && !(timer?.isActive ?? false)) {
        hold.release();
      }
    }
  });
  // a newer save ends the start that runs: only the last code goes live
  void endStart() {
    // also when the code still compiles: it may have read the older files
    replaced = true;
    starting?.cancel();
    starting = null;
  }

  retry = () {
    // a file event of a build can come late: the code that starts has it
    changed.removeWhere(
      (String file) => sameGenerated(file, root, loading ?? generated),
    );
    if (changed.isNotEmpty) endStart();
    runner.run();
  };

  void setBuilding(bool value) {
    building = value;
    buildTimeout?.cancel();
    if (!value) return;
    // build_runner may hang or wait for input and never say the build
    // ended. When it prints nothing for a while, dox stops waiting, so a
    // save still restarts the server. Each output line starts the wait again.
    buildTimeout = Timer(_buildTimeout, () {
      print(
        '\x1B[33m[Dox] build_runner printed nothing for '
        '${_buildTimeout.inSeconds}s, dox does not wait for it..\x1B[0m',
      );
      building = false;
      builds.noBuild();
      if (changed.isNotEmpty) restartAfter(_debounce);
    });
  }

  Completer<void> ready = Completer<void>();
  process = await start(ready: ready);

  watcher.events.listen((WatchEvent event) {
    if (path.extension(event.path) != '.dart' ||
        isIgnoredWatchPath(event.path, root)) {
      return;
    }
    if (!dates.renew(File(event.path))) return;
    if (live &&
        !ownPort &&
        !isGeneratedFile(path.relative(event.path, from: root)) &&
        !needsRestart(path.relative(event.path, from: root)) &&
        !packagesChanged()) {
      hold.hold();
      // not only after the debounce: the requests that wait must not get
      // the code of the save before
      endStart();
    }
    print("\x1B[34m[Dox] File changed: ${path.basename(event.path)}\x1B[0m");
    String file = path.relative(event.path, from: root);
    changed.add(file);
    if (!isGeneratedFile(file)) {
      builds.saved(file);
      // show the error again after each save, also when it is the same
      compileError = null;
    }
    Duration? wait = waitAfterChange(
      changed,
      reload:
          !needsBuild(changed) &&
          shouldHotReload(
            changed,
            hotReload: hotReload && !ownPort,
            hasVmService: vmService != null,
            live: live,
          ),
      live: live,
      building: building,
      // after a build only its generated files come, no other build
      withBuilder: withBuilder && !builds.upToDate,
    );
    // null: the build that runs now restarts the server when it ends
    if (wait != null) restartAfter(wait);
  });

  if (!withBuilder) return;
  // the server says "Server started at" when it is up. When it never says
  // it (an old dox_core, or a crash), build_runner starts after 10 seconds
  // or when the server stops.
  await ready.future.timeout(const Duration(seconds: 10), onTimeout: () {});
  if (_stopping) return;
  Future<Process> watch() {
    return watchBuilder(
      // build_runner is still working: wait longer
      onOutput: () {
        if (building) setBuilding(true);
      },
      onBuildFailed: () => buildFailed = true,
      onBuild: (bool started) {
        if (started) buildFailed = false;
        setBuilding(started);
        if (started) {
          builds.started();
          return;
        }
        builds.ended();
        // The file events of the build can come a bit late (macOS). So look
        // at the files now: a late event is then no change any more.
        changed.addAll(changedGenerated(root, generated));
        if (changed.isNotEmpty) restartAfter(Duration.zero);
      },
    );
  }

  BuilderWatch builderWatch = BuilderWatch(
    start: watch,
    isStopping: () => _stopping,
    // the first build of a watch has no "Starting build" line
    onStart: () {
      buildFailed = false;
      setBuilding(true);
      builds.started();
    },
    // no build runs for a time, so a save does not wait for one. Also apply
    // the files of a build that ended with no "Built" line
    onPause: () {
      setBuilding(false);
      if (changed.isNotEmpty) restartAfter(_debounce);
    },
    // eg. the app has no build_runner: restart without waiting for builds
    onOff: () {
      withBuilder = false;
      buildFailed = false;
      setBuilding(false);
      if (changed.isNotEmpty) restartAfter(_debounce);
    },
  );
  unawaited(builderWatch.run());
}

/// Runs [job] one at a time. A [run] while the job runs does not start a
/// second job: the job runs once more after the current one ends.
class SerialRunner {
  SerialRunner(this.job);

  final Future<void> Function() job;
  bool _running = false;
  bool _again = false;

  /// True when the job runs once more after this one.
  bool get isPending => _again;

  Future<void> run() async {
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    try {
      do {
        _again = false;
        try {
          await job();
        } catch (e) {
          print('\x1B[31m[Dox] $e\x1B[0m');
        }
      } while (_again);
    } finally {
      _running = false;
    }
  }
}

/// Stops [process] and waits until it is gone, so its port is free. When it
/// does not stop in 5 seconds (it ignores SIGTERM), it gets SIGKILL.
Future<void> stopProcess(Process process) async {
  process.kill();
  await process.exitCode.timeout(
    const Duration(seconds: 5),
    onTimeout: () {
      process.kill(ProcessSignal.sigkill);
      return process.exitCode;
    },
  );
}

/// True when dox hot reloads [files] instead of a restart: hot reload is on
/// ([hotReload], no `--no-reload`), the server has its VM service up
/// ([hasVmService]), and every file can be hot reloaded. With [live], see
/// [LiveReload], that is every file that [needsRestart] does not name.
bool shouldHotReload(
  Iterable<String> files, {
  required bool hotReload,
  required bool hasVmService,
  bool live = false,
}) {
  return hotReload &&
      hasVmService &&
      files.isNotEmpty &&
      (live ? !files.any(needsRestart) : files.every(canHotReload));
}

/// True when a change of [file] (relative to the project) always restarts
/// the server: `bin/` starts it, and `db/` holds the migrations.
bool needsRestart(String file) {
  return <String>['bin', 'db'].contains(path.split(file).first);
}

/// How long dox waits after a file change before it reloads or restarts.
/// [changed] are all files changed since the last reload or restart, and
/// [reload] is [shouldHotReload] for them. Returns null when a build runs
/// and a restart is needed: the restart then comes when the build ends.
Duration? waitAfterChange(
  Iterable<String> changed, {
  required bool reload,
  required bool building,
  required bool withBuilder,
  bool live = false,
}) {
  // a hot reload does not wait for build_runner
  if (reload) return live ? _liveDebounce : _debounce;
  if (building) return null;
  // a generated file comes from a build, so no build follows it. Any other
  // change starts a build: wait for it, so the restart uses its output.
  if (withBuilder && !changed.every(isGeneratedFile)) return _buildStartWait;
  return _debounce;
}

/// True when a change of [file] (relative to the project) can be hot
/// reloaded. Only code in `lib/app/` (controllers, services, models, ...).
/// Routes, providers, config, the generated DI container, `bin/` and `db/`
/// run only at start, so they need a restart. Generated `.g.dart` files
/// also need a restart: they hold data (like model columns) that is built
/// once, and a hot reload does not build it again.
bool canHotReload(String file) {
  List<String> parts = path.split(file);
  return parts.length > 2 &&
      parts[0] == 'lib' &&
      parts[1] == 'app' &&
      !file.endsWith('.g.dart');
}

/// The result of a hot reload.
class ReloadResult {
  const ReloadResult(
    this.success, [
    this.compileError,
    this.startError,
    this._oldStopped,
  ]) : isOld = false;

  /// The new code and its generated files are from different saves, so
  /// nothing started.
  const ReloadResult.old()
    : success = false,
      isOld = true,
      compileError = null,
      startError = null,
      _oldStopped = null;

  final bool success;

  /// [LiveReload] only: a file was saved after the build that wrote its
  /// generated part. The next build must end first.
  final bool isOld;

  /// The compiler message when the new code does not compile. The server
  /// then still runs the old code.
  final String? compileError;

  /// The error when the new code compiles but does not start. Only with
  /// [LiveReload], and the server then still runs the old code.
  final String? startError;

  final Future<bool>? _oldStopped;

  /// [LiveReload] only: when the old code stopped. False when it did not, so
  /// the server needs a restart.
  Future<bool> get oldStopped => _oldStopped ?? Future<bool>.value(true);
}

/// The first compiler error in [details], the text of a reload that the VM
/// refused: `lib/a.dart:3:7: Error: ...` and the code lines below it. Null
/// when it has no compiler error.
String? compileErrorOf(String? details) {
  if (details == null) return null;
  List<String> error = <String>[];
  for (String line in details.split('\n')) {
    bool starts = _compileError.hasMatch(line);
    if (error.isEmpty && !starts) continue;
    if (error.isNotEmpty && (starts || line.contains(': Context: '))) break;
    error.add(line);
  }
  return error.isEmpty ? null : error.join('\n').trimRight();
}

final RegExp _compileError = RegExp(r'^\S.*:\d+:\d+: Error: ');

/// True when [error] says that a generated file is not there. A failed build
/// deletes it, and build_runner has already printed the real error.
bool isMissingGenerated(String error) {
  return error.contains('Error when reading') && error.contains('.g.dart');
}

/// The text of each generated file in `lib/` of [root], by its path in the
/// project.
Map<String, String> readGeneratedFiles(String root) {
  Map<String, String> files = <String, String>{};
  Directory lib = Directory(path.join(root, 'lib'));
  if (!lib.existsSync()) return files;
  for (FileSystemEntity entity in lib.listSync(recursive: true)) {
    String file = path.relative(entity.path, from: root);
    if (entity is! File || !isGeneratedFile(file)) continue;
    String? text = _read(entity);
    if (text != null) files[file] = text;
  }
  return files;
}

/// The generated files in `lib/` of [root] that are new, gone or have
/// another text than in [before].
Set<String> changedGenerated(String root, Map<String, String> before) {
  Map<String, String> now = readGeneratedFiles(root);
  return <String>{
    for (String file in <String>{...before.keys, ...now.keys})
      if (before[file] != now[file]) file,
  };
}

/// True when [file] is a generated file with the same text as in [before].
bool sameGenerated(String file, String root, Map<String, String> before) {
  String? text = before[file];
  return text != null && _read(File(path.join(root, file))) == text;
}

/// the text of [file], or null when build_runner deletes it right now
String? _read(File file) {
  try {
    return file.readAsStringSync();
  } on FileSystemException {
    return null;
  }
}

/// Hot reloads the server behind the VM service [uri]. Isolates made with
/// `Isolate.spawn` share one isolate group, and a reload changes the whole
/// group, so it reloads one isolate of each group. The result says if the
/// code does not compile, or if the VM can not do this change.
///
/// The whole reload has a 10 second limit. A server that is stuck (a busy
/// loop, or paused at a breakpoint) can not hang dox: the reload fails and
/// dox restarts the server.
Future<ReloadResult> reloadServer(String uri) async {
  Future<VmService> connecting = _connect(uri);
  try {
    return await _reload(connecting).timeout(const Duration(seconds: 10));
  } on RPCError catch (e) {
    return ReloadResult(false, compileErrorOf(e.details));
  } catch (_) {
    return const ReloadResult(false);
  } finally {
    // also closes a connection that opened after the time limit
    connecting.then(_dispose, onError: (_) {});
  }
}

/// Compiles [entry] with the [compiler] and starts it in the server behind
/// the VM service [uri], see [LiveReload]. Without [start] it is only a
/// check that the code compiles. [isOld] runs after the compiler has read
/// the files: true when they are newer than their generated files.
/// [onStart] runs just before the new code starts: false when a newer save
/// replaces it. [onSlowStart] runs when it needs long to serve.
Future<ReloadResult> reloadLive(
  String uri,
  LiveCompiler compiler,
  String entry, {
  bool start = true,
  bool Function()? isOld,
  bool Function(LiveReload reload)? onStart,
  void Function(LiveReload reload)? onSlowStart,
}) async {
  File kernel = File('${compiler.infoFile}.dill');
  // it connects while the compiler works
  Future<VmService> connecting = _connect(uri)..ignore();
  Future<bool>? oldStopped;
  Timer? slow;
  try {
    String? output = await compiler.compile(entry, kernel);
    if (isOld?.call() ?? false) return const ReloadResult.old();
    if (output != null) {
      return ReloadResult(false, compileErrorOf(output) ?? output);
    }
    if (!start) return const ReloadResult(true);
    LiveReload? reload = await LiveReload.find(await connecting);
    if (reload == null) return const ReloadResult(false);
    if (onStart?.call(reload) == false) {
      return const ReloadResult(false, null, 'newer code replaced it');
    }
    slow = Timer(_slowStart, () => onSlowStart?.call(reload));
    String? error = await reload.start(kernel);
    if (error != null) return ReloadResult(false, null, error);
    oldStopped = reload.stopOld();
    return ReloadResult(true, null, null, oldStopped);
  } catch (_) {
    return const ReloadResult(false);
  } finally {
    slow?.cancel();
    // the server has read it: the next one must be a new file
    if (kernel.existsSync()) kernel.deleteSync();
    Future<VmService> done = connecting;
    if (oldStopped != null) done = oldStopped.then((_) => connecting);
    done.then(_dispose, onError: (_) {});
  }
}

Future<VmService> _connect(String uri) {
  return vmServiceConnectUri(
    convertToWebSocketUrl(serviceProtocolUrl: Uri.parse(uri)).toString(),
  );
}

/// The result for a [report] of a reload that the VM did not do. The VM
/// gives a compile error here, or as an [RPCError].
ReloadResult _refused(ReloadReport report) {
  return ReloadResult(
    false,
    compileErrorOf(
      <Object?>[
        for (Object? notice in report.json?['notices'] as List<dynamic>? ?? [])
          if (notice is Map) notice['message'],
      ].join('\n'),
    ),
  );
}

Future<ReloadResult> _reload(Future<VmService> connecting) async {
  VmService vm = await connecting;
  VM info = await vm.getVM();
  int reloaded = 0;
  for (IsolateGroupRef ref in info.isolateGroups ?? <IsolateGroupRef>[]) {
    IsolateGroup group = await vm.getIsolateGroup(ref.id!);
    List<IsolateRef> isolates = group.isolates ?? <IsolateRef>[];
    if (isolates.isEmpty) continue;
    ReloadReport report = await vm.reloadSources(isolates.first.id!);
    if (report.success != true) return _refused(report);
    reloaded++;
  }
  return ReloadResult(reloaded > 0);
}

Future<void> _dispose(VmService vm) async {
  try {
    await vm.dispose();
  } catch (_) {
    // the reload result does not depend on it
  }
}

/// True when [file] (relative to the project) is written by build_runner:
/// a `.g.dart` file or a file in `lib/generated/`.
bool isGeneratedFile(String file) {
  List<String> parts = path.split(file);
  return file.endsWith('.g.dart') ||
      (parts.length > 2 && parts[0] == 'lib' && parts[1] == 'generated');
}

/// True for a server output line that dox does not show: the DevTools link.
/// The VM service link above it opens DevTools too, so it is the same link.
bool isHiddenServerLine(String line) {
  return line.startsWith(
    'The Dart DevTools debugger and profiler is available',
  );
}

/// Reads the VM service address from the line the Dart VM prints at start.
/// Returns null for any other line.
String? vmServiceUri(String line) {
  return RegExp(r'The Dart VM service is listening on (\S+)')
      .firstMatch(line)
      ?.group(1);
}

/// True when [text] says that a port is not free. The new code starts while
/// the old one still runs, so that is so for a port that the app opens
/// itself. The second text is the one of dart:io, when this process has the
/// port already.
bool isPortTaken(String? text) {
  return text != null &&
      (text.contains('ddress already in use') ||
          text.contains('shared flag to bind()'));
}

/// The new code starts for a long time: say so, and let the next save
/// replace it.
const Duration _slowStart = Duration(seconds: 10);

/// Wait this long after the last change before the restart.
const Duration _debounce = Duration(milliseconds: 200);

/// The same before a [LiveReload]. It is short: the server is never down, so
/// a second reload for a file that comes later costs little. The files of
/// one "save all" come closer together than this.
const Duration _liveDebounce = Duration(milliseconds: 20);

/// With build_runner, wait this long for a build to start after a save.
/// When no build starts, the server restarts anyway.
/// ponytail: a fixed guess. A very slow build_runner start can still give
/// two restarts; then make it an option.
const Duration _buildStartWait = Duration(seconds: 3);

/// Stop waiting for a build when build_runner prints nothing for this long.
const Duration _buildTimeout = Duration(seconds: 60);

/// True when a change of [file] must not restart the server: files in
/// `build/` of the project, or in a hidden folder like `.dart_tool/`.
bool isIgnoredWatchPath(String file, String root) {
  List<String> parts = path.split(path.relative(file, from: root));
  if (parts.first == 'build') return true;
  return parts.any((String part) => part.startsWith('.'));
}

/// Reads a line of `build_runner watch` output. Returns true when a build
/// starts, false when a build ends (passed or failed), and null for any
/// other line.
bool? buildRunnerBuildState(String line) {
  if (line.contains('Starting build #')) return true;
  if (line.contains('Built with build_runner') ||
      line.contains('Failed to build with build_runner')) {
    return false;
  }
  return null;
}

/// True when a `build_runner` stdout line is worth showing: not empty, not a
/// progress line like `  0s dox_builder on 26 inputs: 26 skipped`, and not
/// the start or end of a build.
bool showBuildRunnerLine(String line) {
  if (line.trim().isEmpty) return false;
  if (RegExp(r'^\s*\d+(\.\d+)?m?s ').hasMatch(line)) return false;
  return buildRunnerBuildState(line) == null;
}

/// Starts [entry] (`bin/server.dart`). [ready] completes when the server prints
/// "Server started at" or stops. With [hotReload], the VM service runs on a
/// free local port and [onVmService] gets its address. [onPortTaken] runs
/// for a line that says that a port is not free, and [onServing] for
/// "Server started at".
Future<Process> _startServer({
  required String entry,
  Completer<void>? ready,
  bool hotReload = false,
  void Function(String uri)? onVmService,
  void Function()? onPortTaken,
  void Function()? onServing,
}) async {
  // dox is stopping: a new server would only leave a compiler behind
  if (_stopping) throw StateError('dox is stopping, no new server');
  Directory(path.dirname(_compilerInfoFile)).createSync(recursive: true);
  _usesResidentCompiler = true;
  // the resident compiler keeps the compiled app in memory, so a restart
  // only compiles the changed files
  Process process = await Process.start(
    'dart',
    <String>[
      'run',
      '--resident',
      // no "compiler started" message, dox stops it on exit
      '--quiet',
      // `=` is needed: dart run passes the two-word form on as a VM flag
      '--resident-compiler-info-file=$_compilerInfoFile',
      // port 0 = a free port. It listens on localhost only. DevTools is served
      // too (it does not slow the start): the VM service link opens it.
      if (hotReload) '--enable-vm-service=0',
      entry,
      // dox_core then uses one isolate, when the app does not set a number
    ],
    environment: const <String, String>{'DOX_SERVE': '1'},
  );
  _track(process);
  void show(String line) {
    if (line.isEmpty || isHiddenServerLine(line)) return;
    print(line);
    String? uri = vmServiceUri(line);
    if (uri != null) onVmService?.call(uri);
    if (isPortTaken(line)) onPortTaken?.call();
    if (line.contains('Server started at')) {
      onServing?.call();
      if (!(ready?.isCompleted ?? true)) ready!.complete();
    }
  }

  process.stdout
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen(show);
  process.stderr
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen(show);
  process.exitCode.then((_) {
    if (!(ready?.isCompleted ?? true)) ready!.complete();
  });
  return process;
}

/// Runs `build_runner watch`. [onBuild] gets true when a build starts and
/// false when it ends. [onBuildFailed] runs before that when the build
/// failed. [onOutput] runs for each stdout line.
Future<Process> watchBuilder({
  void Function(bool started)? onBuild,
  void Function()? onBuildFailed,
  void Function()? onOutput,
}) async {
  var process = await Process.start('dart', ['run', 'build_runner', 'watch']);
  _track(process);

  process.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen(
    (String line) {
      onOutput?.call();
      if (line.contains('Failed to build with build_runner')) {
        onBuildFailed?.call();
      }
      bool? started = buildRunnerBuildState(line);
      if (started != null) onBuild?.call(started);
      // errors and warnings of the build, without the progress lines
      if (started == null && showBuildRunnerLine(line)) print(line);
    },
  );

  process.stderr.transform(utf8.decoder).listen((data) {
    List lines = data.split("\n");
    for (String line in lines) {
      if (line.isNotEmpty) {
        print(line);
      }
    }
  });
  return process;
}

/// The warning for an unknown `dox serve` option. The app reads the port
/// from APP_PORT, not from a dox flag. The hint shows the port of
/// `--port=<number>` in [arg], or 8080 for any other option.
String serveOptionWarning(String arg) {
  String port = RegExp(r'^--port=(\d+)$').firstMatch(arg)?.group(1) ?? '8080';
  return '\x1B[33mWarning: $arg is not a serve option, it is ignored. '
      'To set the port, set APP_PORT in .env '
      '(or run APP_PORT=$port dox serve).\x1B[0m';
}

/// `dart run build_runner build`. build_runner removed
/// `--delete-conflicting-outputs`, so it is not passed.
const List<String> buildRunnerBuildArgs = <String>[
  'run',
  'build_runner',
  'build',
];

/// `dox build_runner:build`. Shows all build_runner output and returns
/// its exit code.
Future<int> buildBuilder() => _run('dart', buildRunnerBuildArgs);

/// AOT compile the app for production.
///
/// output (a `dart build cli` bundle):
///   build/bundle/bin/server     native binary (no Dart SDK needed to run)
///   build/bundle/bin/queue      queue worker, when bin/queue.dart exists
///   build/bundle/bin/schedule   scheduler, when bin/schedule.dart exists
///   build/bundle/lib/           native libraries from build hooks (eg. SQLite)
///                               and, on Linux, the code of each program
///   build/bundle/db/            migrations, read at start (no SQLite files)
///   build/bundle/.env.example   copy it to .env or set env vars
///
/// `dart compile exe` can not build packages with build hooks (sqlite3 v3),
/// so this uses `dart build cli`. It is the same AOT compiler.
///
/// `dart run` (used by `dox serve`) is JIT: more memory and slower start.
/// never run production with it.
Future<void> buildServer() async {
  bool usesBuildRunner =
      File('pubspec.yaml').existsSync() &&
      File('pubspec.yaml').readAsStringSync().contains('build_runner');
  if (usesBuildRunner && await _run('dart', buildRunnerBuildArgs) != 0) {
    exitCode = 1;
    return;
  }

  if (await _run('dart', <String>[
        'build',
        'cli',
        '--target',
        'bin/server.dart',
        '--output',
        'build',
      ]) !=
      0) {
    exitCode = 1;
    return;
  }

  // the worker and the scheduler run as their own processes in production
  for (String name in <String>['queue', 'schedule']) {
    if (!File('bin/$name.dart').existsSync()) continue;
    if (await _run('dart', <String>[
          'build',
          'cli',
          '--target',
          'bin/$name.dart',
          '--output',
          'build/$name',
        ]) !=
        0) {
      exitCode = 1;
      return;
    }
    addToBundle(Directory('build/$name/bundle'), Directory('build/bundle'));
    Directory('build/$name').deleteSync(recursive: true);
  }

  Directory oldDb = Directory('build/bundle/db');
  if (oldDb.existsSync()) oldDb.deleteSync(recursive: true);
  if (Directory('db').existsSync()) {
    _copyDir(Directory('db'), 'build/bundle/db');
  }
  if (File('.env.example').existsSync()) {
    File('.env.example').copySync('build/bundle/.env.example');
  }
  print(
    '\x1B[32m[Dox] Built build/bundle. Run it with: '
    'cd build/bundle && ./bin/server\x1B[0m',
  );
}

/// Copies the files of the bundle of one program into the bundle [to].
/// The binary is not always the full program: on Linux its code is in
/// `lib/libdartaot<name>.so`, and on Windows its name ends with `.exe`.
/// A native library that two programs use has one name, so it is in
/// [to] one time.
void addToBundle(Directory from, Directory to) {
  for (FileSystemEntity entity in from.listSync(recursive: true)) {
    if (entity is! File) continue;
    String relative = path.relative(entity.path, from: from.path);
    File target = File(path.join(to.path, relative));
    target.parent.createSync(recursive: true);
    entity.copySync(target.path);
  }
}

/// run a command with its output shown, return the exit code
Future<int> _run(String command, List<String> args) async {
  Process process = await Process.start(
    command,
    args,
    mode: ProcessStartMode.inheritStdio,
  );
  return process.exitCode;
}

void _copyDir(Directory from, String to) {
  for (FileSystemEntity entity in from.listSync(recursive: true)) {
    String target = path.join(to, path.relative(entity.path, from: from.path));
    if (entity is Directory) {
      Directory(target).createSync(recursive: true);
    } else if (entity is File) {
      // never ship the local SQLite database (dev data) in the bundle
      if (isSqliteFile(entity.path)) continue;
      File(target).parent.createSync(recursive: true);
      entity.copySync(target);
    }
  }
}

/// `dox.sqlite`, `dox.sqlite-wal`, `dox.sqlite-shm`, `app.db`, ...
/// and `dox.sqlite.lock`, the lock file of dox_migration.
bool isSqliteFile(String file) {
  return RegExp(r'\.(sqlite3?|db)(-wal|-shm|-journal|\.lock)?$').hasMatch(file);
}
