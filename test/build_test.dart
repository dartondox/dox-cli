import 'dart:io';

import 'package:dox/src/tools/server_serve.dart';
import 'package:test/test.dart';

void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('dox_bundle_');
  });

  tearDown(() {
    temp.deleteSync(recursive: true);
  });

  void write(String file, String text) {
    File('${temp.path}/$file')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
  }

  test('a program brings its binary and its libraries to the bundle', () {
    // Linux has one `libdartaot<name>.so` for each program
    write('bundle/bin/server', 'server');
    write('bundle/lib/libdartaotserver.so', 'server code');
    write('bundle/lib/libsqlite3.so', 'sqlite');
    write('queue/bin/queue', 'queue');
    write('queue/lib/libdartaotqueue.so', 'queue code');
    write('queue/lib/libsqlite3.so', 'sqlite');

    addToBundle(
      Directory('${temp.path}/queue'),
      Directory('${temp.path}/bundle'),
    );

    List<String> files = <String>[
      for (FileSystemEntity file in Directory(
        '${temp.path}/bundle',
      ).listSync(recursive: true))
        if (file is File)
          file.path.substring(temp.path.length + 8).replaceAll('\\', '/'),
    ]..sort();
    expect(files, <String>[
      'bin/queue',
      'bin/server',
      'lib/libdartaotqueue.so',
      'lib/libdartaotserver.so',
      'lib/libsqlite3.so',
    ]);
  });

  test('every program of the `dox build` bundle starts', () async {
    write('pubspec.yaml', 'name: build_app\nenvironment:\n  sdk: ^3.10.0\n');
    for (String name in <String>['server', 'queue', 'schedule']) {
      write(
        'bin/$name.dart',
        "void main(List<String> args) => print('$name \${args.join()}');\n",
      );
    }
    ProcessResult get = await Process.run(Platform.resolvedExecutable, <String>[
      'pub',
      'get',
      '--offline',
    ], workingDirectory: temp.path);
    expect(get.exitCode, 0, reason: '${get.stdout}${get.stderr}');

    ProcessResult build = await Process.run(
      Platform.resolvedExecutable,
      <String>[
        '--packages=${Directory.current.path}/.dart_tool/package_config.json',
        '${Directory.current.path}/bin/dox.dart',
        'build',
      ],
      workingDirectory: temp.path,
    );
    expect(build.exitCode, 0, reason: '${build.stdout}${build.stderr}');

    String end = Platform.isWindows ? '.exe' : '';
    for (String name in <String>['server', 'queue', 'schedule']) {
      ProcessResult run = await Process.run(
        '${temp.path}/build/bundle/bin/$name$end',
        <String>['work'],
      );
      expect(run.exitCode, 0, reason: '$name: ${run.stdout}${run.stderr}');
      expect('${run.stdout}'.trim(), '$name work');
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}
