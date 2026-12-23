import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dox/src/utils/build_hint.dart';
import 'package:test/test.dart';

void main() {
  late Directory app;

  setUp(() => app = Directory.systemTemp.createTempSync('dox_hint_'));
  tearDown(() => app.deleteSync(recursive: true));

  String hint() {
    List<String> lines = <String>[];
    runZoned(
      () => printBuildHint('make a.g.dart', root: app.path),
      zoneSpecification: ZoneSpecification(
        print: (Zone self, ZoneDelegate parent, Zone zone, String line) {
          lines.add(line);
        },
      ),
    );
    return lines.single;
  }

  const String build = 'Run `dox build_runner:build` to make a.g.dart.';

  test('with no build_runner, it names the build command', () {
    expect(hint(), build);
    File('${app.path}/.dart_tool/build/lock/build_runner.lock')
        .createSync(recursive: true);
    expect(hint(), build);
  });

  test('while build_runner runs, it does not ask for a second one', () async {
    File lock = File('${app.path}/.dart_tool/build/lock/build_runner.lock')
      ..createSync(recursive: true);
    // the lock must be in another process, like the one of `dox serve`
    File script = File('${app.path}/hold.dart')
      ..writeAsStringSync('''
import 'dart:io';

void main(List<String> args) {
  File(args[0]).openSync(mode: FileMode.append).lockSync(FileLock.exclusive);
  print('locked');
  stdin.readLineSync();
}
''');
    Process holder = await Process.start(Platform.resolvedExecutable, <String>[
      script.path,
      lock.path,
    ]);
    addTearDown(holder.kill);
    await holder.stdout.transform(utf8.decoder).first;

    expect(hint(), isNot(contains('Run `dox build_runner:build`')));
    expect(hint(), contains('make a.g.dart'));
    holder.stdin.writeln();
    await holder.exitCode;
    expect(hint(), build);
  });

  test('a lock file that can not be opened is not an error', () {
    File lock = File('${app.path}/.dart_tool/build/lock/build_runner.lock')
      ..createSync(recursive: true);
    Process.runSync('chmod', <String>['000', lock.path]);
    expect(hint(), build);
  }, testOn: '!windows');
}
