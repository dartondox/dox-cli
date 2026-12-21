import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dox/src/tools/live_reload.dart';
import 'package:dox/src/tools/server_serve.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

/// A program with two isolate groups and the service extensions of
/// `LiveServer` of dox_core. It prints each call and the code it runs.
const String _program = r'''
import 'dart:convert';
import 'dart:developer';
import 'dart:io';
import 'dart:isolate';

import 'code.dart';

late String state;

Future<ServiceExtensionResponse> answer(String method, Map<String, String> _) async {
  String name = '${Isolate.current.debugName} ${method.split('.').last}';
  String? error;
  if (method.endsWith('start')) {
    print('$name ${code()}');
    if (code() == 'broken') error = 'no start';
    if (error == null) state = 'serves';
  }
  if (method.endsWith('stop')) {
    print(name);
    state = 'waits';
  }
  return ServiceExtensionResponse.result(
    jsonEncode(<String, Object?>{'state': state, 'error': error}),
  );
}

Future<void> main() async {
  ReceivePort();
  bool second = Isolate.current.debugName == 'second';
  state = second ? 'waits' : 'serves';
  for (String name in <String>['start', 'stop', 'state']) {
    registerExtension('ext.dox.live.$name', answer);
  }
  if (!second) {
    await Isolate.spawnUri(Platform.script, <String>[], null, debugName: 'second');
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

  test('a live reload waits a short time', () {
    expect(
      waitAfterChange(
        <String>['lib/routes/api.dart'],
        reload: true,
        building: true,
        withBuilder: true,
        live: true,
      ),
      const Duration(milliseconds: 50),
    );
  });

  test('a file with a generated part waits for the build', () {
    write('lib/a.dto.dart', '');
    write('lib/a.dto.g.dart', '');
    write('lib/b.dart', '');
    expect(hasGeneratedPart('lib/a.dto.dart', dir.path), isTrue);
    expect(hasGeneratedPart('lib/a.dto.g.dart', dir.path), isFalse);
    expect(hasGeneratedPart('lib/b.dart', dir.path), isFalse);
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

  test('a live reload loads the group that waits, then swaps', () async {
    File code = write('code.dart', "String code() => 'one';");
    write('main.dart', _program);
    Process process = await Process.start('dart', <String>[
      '--enable-vm-service=0',
      path.join(dir.path, 'main.dart'),
    ]);
    addTearDown(() => stopProcess(process));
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

    // the check before a restart: nothing starts or stops
    code.writeAsStringSync("String code() => 'two';");
    ReloadResult result = await reloadServer(uri, live: true, start: false);
    expect(result.success, isTrue);
    expect(lines, isEmpty);

    result = await reloadServer(uri, live: true);
    expect(result.success, isTrue);
    expect(await result.oldStopped, isTrue);
    expect(lines, <String>['second start two', 'main stop']);

    // the next one uses the other group
    lines.clear();
    code.writeAsStringSync("String code() => 'three';");
    result = await reloadServer(uri, live: true);
    expect(await result.oldStopped, isTrue);
    expect(lines, <String>['main start three', 'second stop']);

    // it does not start, or does not compile: the old one is not stopped
    lines.clear();
    code.writeAsStringSync("String code() => 'broken';");
    result = await reloadServer(uri, live: true);
    expect(result.success, isFalse);
    expect(result.startError, 'no start');
    code.writeAsStringSync("String code() => 'four'");
    result = await reloadServer(uri, live: true);
    expect(result.success, isFalse);
    expect(result.compileError, contains('code.dart:1:'));
    expect(lines, <String>['second start broken']);
  }, timeout: const Timeout(Duration(seconds: 60)));
}
