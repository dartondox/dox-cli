import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dox/src/tools/build_tracker.dart';
import 'package:dox/src/tools/live_reload.dart';
import 'package:dox/src/tools/server_serve.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';
import 'package:vm_service/utils.dart';
import 'package:vm_service/vm_service.dart';
import 'package:vm_service/vm_service_io.dart';

/// A program with the service extensions of `LiveServer` of dox_core. It
/// prints each call and the code that starts.
const String _program = r'''
import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'dart:isolate';

import 'code.dart';

Isolate? old;
Isolate? now;

void sleep(Object? _) => Timer(const Duration(days: 1), () {});

Future<ServiceExtensionResponse> start(String _, Map<String, String> args) async {
  ReceivePort port = ReceivePort();
  Isolate next = await Isolate.spawnUri(
    Uri.file(args['kernel']!),
    <String>[],
    port.sendPort,
  );
  String text = await port.first as String;
  print('start $text');
  if (text == 'broken') return answer('no start');
  old = now;
  now = next;
  return answer(null);
}

Future<ServiceExtensionResponse> stop(String _, Map<String, String> args) async {
  print('stop');
  old?.kill();
  return answer(null);
}

ServiceExtensionResponse answer(String? error) {
  return ServiceExtensionResponse.result(
    jsonEncode(<String, Object?>{'error': error}),
  );
}

Future<void> main(List<String> args, [Object? message]) async {
  ReceivePort();
  if (message is SendPort) {
    // an isolate that the app forgets to stop
    await Isolate.spawn(sleep, null, debugName: 'left ${code()}');
    message.send(code());
    return;
  }
  registerExtension('ext.dox.live.start', start);
  registerExtension('ext.dox.live.stop', stop);
  for (String name in <String>['ext.dox.live.hold', 'ext.dox.live.release']) {
    registerExtension(name, (String method, Map<String, String> _) async {
      print(method);
      return answer(null);
    });
  }
}
''';

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('dox_live_'));
  tearDown(() => dir.deleteSync(recursive: true));

  File write(String file, String text) {
    return File(path.join(dir.path, file))
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
  }

  test('only bin/ and db/ restart a live server', () {
    expect(needsRestart(path.join('bin', 'server.dart')), isTrue);
    expect(needsRestart(path.join('db', 'migration', 'a.dart')), isTrue);
    expect(needsRestart(path.join('lib', 'routes', 'api.dart')), isFalse);

    bool reloads(List<String> files) {
      return shouldHotReload(
        files,
        hotReload: true,
        hasVmService: true,
        live: true,
      );
    }

    expect(reloads(<String>['lib/config/app.dart', 'lib/a.g.dart']), isTrue);
    expect(reloads(<String>['lib/config/app.dart', 'bin/a.dart']), isFalse);
    expect(reloads(<String>[]), isFalse);
  });

  test('isPortTaken knows the texts of the OS and of dart:io', () {
    expect(isPortTaken('OS Error: Address already in use, errno = 48'), isTrue);
    expect(isPortTaken('dox_http_native: address already in use'), isTrue);
    expect(isPortTaken('The shared flag to bind() needs to be `true`'), isTrue);
    expect(isPortTaken('Connection refused'), isFalse);
    expect(isPortTaken(null), isFalse);
  });

  test('a live reload waits a short time', () {
    expect(
      waitAfterChange(
        <String>['lib/routes/api.dart'],
        reload: true,
        building: true,
        withBuilder: true,
        live: true,
      ),
      const Duration(milliseconds: 20),
    );
  });

  test('a save during a build needs the next build', () {
    DateTime start = DateTime.now().add(const Duration(minutes: 1));
    DateTime at(int ms) => start.add(Duration(milliseconds: ms));
    String dto = path.join('lib', 'a.dto.dart');
    String part = path.join('lib', 'a.dto.g.dart');
    String plain = path.join('lib', 'b.dart');
    File file = write(dto, '');
    write(part, '');
    write(plain, '');
    BuildTracker builds = BuildTracker(dir.path, now: start);
    expect(builds.isOld(dto), isFalse);

    // one save, one build
    builds.saved(dto, now: at(0));
    builds.saved(dto, now: at(10));
    expect(builds.isOld(dto), isTrue);
    builds.started(now: at(300));
    expect(builds.isOld(dto), isTrue);
    builds.ended();
    expect(builds.isOld(dto), isFalse);
    expect(builds.upToDate, isTrue);

    // a second save while the build works, or right before its first line
    for (int second in <int>[2000, 1250]) {
      BuildTracker builds = BuildTracker(dir.path, now: start);
      builds.saved(dto, now: at(1000));
      if (second < 1300) builds.saved(dto, now: at(second));
      builds.started(now: at(1300));
      if (second > 1300) builds.saved(dto, now: at(second));
      builds.ended();
      expect(builds.isOld(dto), isTrue, reason: 'saved at $second');
      builds.started(now: at(2600));
      builds.ended();
      expect(builds.isOld(dto), isFalse);
    }

    // a file with no generated part is not old, but the build is not done
    builds.saved(plain, now: at(3000));
    expect(builds.isOld(plain), isFalse);
    expect(builds.upToDate, isFalse);
    // no build came for it
    builds.noBuild(now: at(6000));
    expect(builds.upToDate, isTrue);

    // the disk says it before the file event comes
    expect(builds.anyOld(<String>[part]), isFalse);
    file.setLastModifiedSync(at(7000));
    expect(builds.anyOld(<String>[part], now: at(7001)), isTrue);
    // a file from a shared folder with another clock
    expect(builds.anyOld(<String>[part], now: at(6900)), isFalse);
    builds.started(now: at(7300));
    builds.ended();
    expect(builds.anyOld(<String>[part], now: at(8000)), isFalse);
  });

  test('changedGenerated finds new, changed and deleted files', () {
    File same = write('lib/same.g.dart', 'a');
    write('lib/changed.g.dart', 'a');
    File gone = write('lib/gone.g.dart', 'a');
    Map<String, String> before = readGeneratedFiles(dir.path);
    expect(changedGenerated(dir.path, before), isEmpty);

    same.writeAsStringSync('a');
    write('lib/changed.g.dart', 'b');
    write('lib/new.g.dart', 'a');
    gone.deleteSync();
    expect(changedGenerated(dir.path, before), <String>{
      path.join('lib', 'changed.g.dart'),
      path.join('lib', 'new.g.dart'),
      path.join('lib', 'gone.g.dart'),
    });
  });

  test('the entry file is only for a dox_core with LiveServer', () {
    String app = path.join(dir.path, 'apps', 'one');
    Directory(app).createSync(recursive: true);
    expect(LiveReload.writeEntry(app), isNull);

    // a pub workspace has one package config, above the app
    write(
      '.dart_tool/package_config.json',
      jsonEncode(<String, Object?>{
        'packages': <Object?>[
          <String, Object?>{
            'name': 'dox_core',
            'rootUri': '../dox_core',
            'packageUri': 'lib/',
          },
        ],
      }),
    );
    expect(LiveReload.writeEntry(app), isNull);

    write('dox_core/lib/isolate/live_server.dart', '');
    String entry = path.join('.dart_tool', 'dox', 'serve.dart');
    expect(LiveReload.writeEntry(app), entry);
    expect(
      File(path.join(app, entry)).readAsStringSync(),
      contains("import '../../bin/server.dart' as app;"),
    );
  }, testOn: '!windows');

  test('a live reload starts the new code, then stops the old', () async {
    String root = dir.resolveSymbolicLinksSync();
    File code = write('code.dart', "String code() => 'one';");
    write('main.dart', _program);
    write(
      '.dart_tool/package_config.json',
      '{"configVersion": 2, "packages": []}',
    );
    LiveCompiler compiler = LiveCompiler(path.join(root, 'compiler'), root);
    Process process = await Process.start('dart', <String>[
      'run',
      '--resident',
      '--quiet',
      '--resident-compiler-info-file=${compiler.infoFile}',
      '--enable-vm-service=0',
      'main.dart',
    ], workingDirectory: root);
    addTearDown(() async {
      await stopProcess(process);
      await Process.run('dart', <String>[
        'compilation-server',
        'shutdown',
        '--resident-compiler-info-file',
        compiler.infoFile,
      ]);
    });
    unawaited(process.stderr.drain<void>());
    List<String> lines = <String>[];
    Completer<String> found = Completer<String>();
    process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((String line) {
          String? uri = vmServiceUri(line);
          if (uri != null) found.complete(uri);
          if (!line.startsWith('The Dart')) lines.add(line);
        });
    String uri = await found.future;
    VmService vm = await vmServiceConnectUri(
      convertToWebSocketUrl(serviceProtocolUrl: Uri.parse(uri)).toString(),
    );
    addTearDown(vm.dispose);

    // the isolates that an app left behind
    Future<List<String>> left() async {
      return <String>[
        for (IsolateRef isolate in (await vm.getVM()).isolates!)
          if (isolate.name!.startsWith('left')) isolate.name!,
      ];
    }

    // the check before a restart: nothing starts or stops
    code.writeAsStringSync("String code() => 'two';");
    ReloadResult result = await reloadLive(
      uri,
      compiler,
      'main.dart',
      start: false,
    );
    expect(result.success, isTrue);
    expect(lines, isEmpty);

    for (String text in <String>['two', 'three']) {
      lines.clear();
      code.writeAsStringSync("String code() => '$text';");
      result = await reloadLive(uri, compiler, 'main.dart');
      expect(result.success, isTrue);
      expect(await result.oldStopped, isTrue);
      expect(lines, <String>['start $text', 'stop']);
      expect(await left(), <String>['left $text']);
    }

    // it does not start, or does not compile: the old one is not stopped
    lines.clear();
    code.writeAsStringSync("String code() => 'broken';");
    result = await reloadLive(uri, compiler, 'main.dart');
    expect(result.success, isFalse);
    expect(result.startError, 'no start');
    code.writeAsStringSync("String code() => 'four'");
    result = await reloadLive(uri, compiler, 'main.dart');
    expect(result.success, isFalse);
    expect(result.compileError, startsWith('code.dart:1:'));
    expect(lines, <String>['start broken']);
    expect(await left(), <String>['left three']);

    // a newer save came during the compile: nothing starts
    lines.clear();
    code.writeAsStringSync("String code() => 'five';");
    result = await reloadLive(
      uri,
      compiler,
      'main.dart',
      onStart: (LiveReload _) => false,
    );
    expect(result.success, isFalse);
    expect(result.startError, contains('newer code'));
    expect(lines, isEmpty);

    // the calls of a hold come in their order, also right after `open`
    LiveHold hold = LiveHold((String uri) async => vm);
    hold.hold();
    hold.open(uri);
    hold.hold();
    hold.release();
    for (int i = 0; i < 100 && lines.length < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(lines, <String>['ext.dox.live.hold', 'ext.dox.live.release']);

    // a connection that fails, and one that is lost, opens again
    lines.clear();
    int opened = 0;
    VmService? last;
    hold = LiveHold((String uri) async {
      if (++opened == 1) throw const SocketException('not yet');
      return last = await vmServiceConnectUri(
        convertToWebSocketUrl(serviceProtocolUrl: Uri.parse(uri)).toString(),
      );
    });
    hold.open(uri);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    for (int calls = 1; calls <= 2; calls++) {
      hold.hold();
      for (int i = 0; i < 100 && lines.length < calls; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(lines, hasLength(calls));
      await last!.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(opened, 3);

    // saved after its build: nothing starts, and no error is shown
    result = await reloadLive(uri, compiler, 'main.dart', isOld: () => true);
    expect(result.isOld, isTrue);
    expect(result.compileError, isNull);

    // no compiler: the caller restarts the server
    result = await reloadLive(
      uri,
      LiveCompiler(path.join(root, 'none'), root),
      'main.dart',
    );
    expect(result.success, isFalse);
    expect(result.compileError ?? result.startError, isNull);
  }, timeout: const Timeout(Duration(seconds: 60)));
}
