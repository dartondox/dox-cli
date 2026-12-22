import 'dart:async';
import 'dart:io';

import 'package:dox/src/command_registry.dart';
import 'package:dox/src/tools/add_package.dart';
import 'package:dox/src/tools/project_upgrade.dart';
import 'package:test/test.dart';

/// Records the `dart` commands. `pub upgrade` writes [version] of dox_core,
/// like pub does. The command that starts with [fails] gives exit code 1.
class FakeDart extends DartRunner {
  FakeDart(this.version, {this.fails});

  final String version;
  final String? fails;
  final List<String> calls = <String>[];

  @override
  Future<int> run(List<String> args, String folder) async {
    String call = args.join(' ');
    calls.add(call);
    if (call.startsWith('pub upgrade') && !args.contains('--dry-run')) {
      File('$folder/pubspec.lock').writeAsStringSync(lock(version));
      File('$folder/pubspec.yaml').writeAsStringSync('changed: true\n');
    }
    return fails != null && call.startsWith(fails!) ? 1 : 0;
  }
}

String lock(String version) {
  return 'packages:\n  dox_core:\n    source: hosted\n    version: "$version"\n';
}

const String pubspec = '''
name: app
dependencies:
  dox_core: ^3.2.9
  dox_http_server: ^0.0.8
  dox_orm:
    hosted: https://pub.example.com
    version: ^3.2.0
  dox_view:
    path: ../dox-view
  dox_auth:
    git: https://example.com/dox-auth.git
  path: ^1.9.0
dev_dependencies:
  dox_builder: ^3.2.3
  ioredis:
  build_runner: ^2.4.13
''';

const String upgrade =
    'pub upgrade --major-versions --tighten '
    'dox_core dox_http_server dox_orm dox_builder ioredis';

void main() {
  late Directory root;
  late List<String> output;

  File file(String path) => File('${root.path}/$path');

  void write(String path, String text) {
    file(path)
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync('dox_upgrade_');
    write('pubspec.yaml', pubspec);
    write('pubspec.lock', lock('3.2.9'));
    exitCode = 0;
  });

  tearDown(() {
    root.deleteSync(recursive: true);
    exitCode = 0;
  });

  Future<List<String>> run(
    FakeDart dart, [
    List<String> args = const <String>[],
  ]) async {
    output = <String>[];
    await runZoned(
      () => ProjectUpgrade(root: root, runner: dart).run(args),
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, String line) => output.add(line),
      ),
    );
    return dart.calls;
  }

  /// an app of Dox 3.1 with the database queue
  void writeQueue() {
    write('pubspec.lock', lock('3.1.1'));
    write(
      'lib/queue_provider.dart',
      "import 'package:dox_queue/dox_queue.dart';\n"
          'class AppQueueProvider extends QueueProvider {}\n',
    );
    write(
      'db/migration/queue.dart',
      'import "package:dox_queue/dox_queue.dart";\n'
          'up(s) => QueueTables.up(s);\n',
    );
    write('build.yaml', 'dox_queue:jobs:\n  enabled: true\n');
  }

  test('raises the hosted Dox packages, then builds and analyzes', () async {
    expect(await run(FakeDart('3.3.0')), <String>[
      upgrade,
      'run build_runner build',
      'analyze --no-fatal-warnings',
    ]);
    expect(exitCode, 0);
    expect(output.last, contains('Upgraded dox_core from 3.2.9 to 3.3.0.'));
  });

  test('puts the files back when 3.3 is not available', () async {
    writeQueue();
    for (String version in <String>['3.2.20', '3.3.0-beta.1', '4.0.0']) {
      expect(await run(FakeDart(version)), <String>[
        upgrade,
        'pub get --offline',
      ]);
      expect(exitCode, 1);
      expect(file('pubspec.yaml').readAsStringSync(), pubspec);
      expect(file('pubspec.lock').readAsStringSync(), lock('3.1.1'));
      expect(output.last, contains(version));
      expect(file('build.yaml').readAsStringSync(), contains('dox_queue:'));
    }
  });

  test('puts the files back when pub fails', () async {
    await run(FakeDart('3.3.0', fails: 'pub upgrade'));
    expect(exitCode, 1);
    expect(file('pubspec.yaml').readAsStringSync(), pubspec);

    exitCode = 0;
    writeQueue();
    await run(FakeDart('3.3.0', fails: 'pub add'));
    expect(exitCode, 1);
    expect(file('pubspec.yaml').readAsStringSync(), pubspec);
    expect(
      file('lib/queue_provider.dart').readAsStringSync(),
      contains('extends QueueProvider'),
    );
  });

  test(
    'keeps the new versions when the build or the code has errors',
    () async {
      List<String> calls = await run(FakeDart('3.3.0', fails: 'run'));
      expect(calls.last, 'run build_runner build');
      expect(exitCode, 1);
      expect(output.last, contains('dox build_runner:build'));

      exitCode = 0;
      write('pubspec.yaml', pubspec);
      write('pubspec.lock', lock('3.2.9'));
      await run(FakeDart('3.3.0', fails: 'analyze'));
      expect(exitCode, 1);
      expect(output.last, contains('dox_core is now 3.3.0'));
      expect(file('pubspec.lock').readAsStringSync(), lock('3.3.0'));
    },
  );

  test('moves the database queue and build.yaml of a 3.1 app', () async {
    writeQueue();
    expect(await run(FakeDart('3.3.0')), <String>[
      upgrade,
      'pub add dox_queue_database',
      'fix --apply --code=unused_import db/migration/queue.dart',
      'fix --apply --code=unused_import lib/queue_provider.dart',
      'run build_runner build',
      'analyze --no-fatal-warnings',
    ]);
    const String added =
        "import 'package:dox_queue_database/dox_queue_database.dart';\n";
    expect(
      file('lib/queue_provider.dart').readAsStringSync(),
      "import 'package:dox_queue/dox_queue.dart';\n${added}class "
      'AppQueueProvider extends DatabaseQueueProvider {}\n',
    );
    expect(
      file('db/migration/queue.dart').readAsStringSync(),
      'import "package:dox_queue/dox_queue.dart";\n'
      '${added}up(s) => QueueTables.up(s);\n',
    );
    expect(
      file('build.yaml').readAsStringSync(),
      'dox_builder:jobs:\n  enabled: true\n',
    );
    expect(output.join('\n'), contains('level is now status'));
  });

  test('finds the queue with each type of import', () async {
    const String added =
        "import 'package:dox_queue_database/dox_queue_database.dart';\n";
    writeQueue();
    write(
      'lib/queue_provider.dart',
      "import 'package:dox_queue/dox_queue.dart' show QueueProvider;\n"
          'class A extends QueueProvider {}\n',
    );
    write(
      'db/migration/queue.dart',
      "import 'package:dox_queue/dox_queue.dart'\n    as q;\n"
          'up(s) => q.QueueTables.up(s);\n',
    );
    await run(FakeDart('3.3.0'));
    expect(
      file('lib/queue_provider.dart').readAsStringSync(),
      "import 'package:dox_queue/dox_queue.dart' show QueueProvider;\n"
      '${added}class A extends DatabaseQueueProvider {}\n',
    );
    expect(
      file('db/migration/queue.dart').readAsStringSync(),
      "import 'package:dox_queue/dox_queue.dart'\n    as q;\n"
      '${added}up(s) => QueueTables.up(s);\n',
    );
    expect(output.join('\n'), isNot(contains('Make your queue provider')));
  });

  test('says when it does not find the provider of the queue', () async {
    writeQueue();
    write('lib/queue_provider.dart', 'class A extends MyProvider {}\n');
    await run(FakeDart('3.3.0'));
    expect(output.join('\n'), contains('Make your queue provider extend'));
  });

  test('does not edit a part, and knows a queue with its own tables', () async {
    writeQueue();
    const String part =
        "part of 'app.dart';\nclass A extends QueueProvider {}\n";
    write('lib/queue_provider.dart', part);
    await run(FakeDart('3.3.0'));
    expect(file('lib/queue_provider.dart').readAsStringSync(), part);
    expect(output.join('\n'), contains('Make your queue provider extend'));

    write('pubspec.yaml', pubspec);
    write('pubspec.lock', lock('3.1.1'));
    file('db/migration/queue.dart').deleteSync();
    write('lib/queue.dart', "var a = QueueConfig(driver: 'database');");
    await run(FakeDart('3.3.0'));
    expect(output.join('\n'), contains('(add it with `dart pub add`)'));

    // only a comment names the database
    write('pubspec.yaml', pubspec);
    write('pubspec.lock', lock('3.1.1'));
    write(
      'lib/queue.dart',
      "/* QueueConfig(driver: 'database') */ var a = QueueConfig(\n"
          "  // driver: 'database',\n"
          "  url: 'redis://a', driver: 'redis' // or driver: 'database'\n);",
    );
    await run(FakeDart('3.3.0'));
    expect(output.join('\n'), isNot(contains('Make your queue provider')));

    // a URL is not a comment
    write('pubspec.yaml', pubspec);
    write('pubspec.lock', lock('3.1.1'));
    write('lib/queue.dart', "QueueConfig(url: 'x://a', driver: 'database');");
    await run(FakeDart('3.3.0'));
    expect(output.join('\n'), contains('Make your queue provider'));
    file('lib/queue.dart').deleteSync();

    // the provider and the tables are both in a part
    write('pubspec.yaml', pubspec);
    write('pubspec.lock', lock('3.1.1'));
    write('db/queue.dart', "part of 'x.dart';\nup(s) => QueueTables.up(s);");
    List<String> calls = await run(FakeDart('3.3.0'));
    expect(calls, isNot(contains('pub add dox_queue_database')));
    expect(output.join('\n'), contains('(add it with `dart pub add`)'));
  });

  test('stops before any change when a file is not UTF-8', () async {
    for (String path in <String>['lib/queue_provider.dart', 'build.yaml']) {
      exitCode = 0;
      writeQueue();
      file(path).writeAsBytesSync(<int>[10, 35, 0xE9], mode: FileMode.append);
      expect(await run(FakeDart('3.3.0')), isEmpty);
      expect(exitCode, 1);
      expect(output.last, contains('$path is not a UTF-8 file'));
    }
  });

  test('adds the import after the last one', () async {
    writeQueue();
    write(
      'lib/queue_provider.dart',
      "import 'a.dart';\nimport 'b.dart';\nclass A extends QueueProvider {}\n",
    );
    await run(FakeDart('3.3.0'));
    expect(
      file('lib/queue_provider.dart').readAsStringSync(),
      startsWith("import 'a.dart';\nimport 'b.dart';\nimport 'package:dox_q"),
    );
  });

  test('the dry run checks a version in a map', () async {
    write('pubspec.yaml', 'dependencies:\n  dox_core:\n    version: ^3.2.0\n');
    List<String> calls = await run(FakeDart('3.3.0'), <String>['--dry-run']);
    expect(calls.last, 'pub add --dry-run dox_core:^3.3.0');

    write(
      'pubspec.yaml',
      'dependencies:\n  dox_core:\n    hosted: https://x.y\n',
    );
    calls = await run(FakeDart('3.3.0'), <String>['--dry-run']);
    expect(calls, hasLength(1));
    expect(output.join('\n'), contains('can not check if dox_core'));
  });

  test('a source file that is not UTF-8 does not stop the command', () async {
    writeQueue();
    file('lib/latin.dart')
      ..createSync(recursive: true)
      ..writeAsBytesSync(<int>[
        47,
        47,
        0xE9,
        10,
        ...'fileThreads: 2'.codeUnits,
      ]);
    await run(FakeDart('3.3.0'));
    expect(exitCode, 0);
    expect(output.join('\n'), contains('lib/latin.dart:2: fileThreads'));
  });

  test('leaves a queue that uses dox_queue_database', () async {
    writeQueue();
    write('pubspec.yaml', '$pubspec  dox_queue_database: ^3.2.0\n');
    List<String> calls = await run(FakeDart('3.3.0'));
    expect(calls, isNot(contains('pub add dox_queue_database')));
  });

  test('does not run build_runner in an app without it', () async {
    write('pubspec.yaml', 'dependencies:\n  dox_core: ^3.2.0\n');
    expect(
      await run(FakeDart('3.3.0')),
      isNot(contains('run build_runner build')),
    );
  });

  test('says what changed in 3.2 for an older app', () async {
    write('pubspec.lock', lock('3.1.1'));
    await run(FakeDart('3.3.0'));
    expect(output.join('\n'), isNot(contains('scheduler')));

    write('pubspec.yaml', pubspec);
    write('pubspec.lock', lock('3.1.1'));
    write('bin/schedule.dart', 'main() {}');
    write('lib/db.dart', 'var a = Pool(maxConnectionAge: x);');
    await run(FakeDart('3.3.0'));
    expect(output.join('\n'), contains('scheduler does not run queue jobs'));
    expect(output.join('\n'), contains('lib/db.dart:1: maxConnectionAge'));
  });

  test('a queue with no tables stays as it is', () async {
    writeQueue();
    file('db/migration/queue.dart').deleteSync();
    List<String> calls = await run(FakeDart('3.3.0'));
    expect(calls, isNot(contains('pub add dox_queue_database')));
    expect(
      file('lib/queue_provider.dart').readAsStringSync(),
      contains('extends QueueProvider'),
    );
  });

  test('--dry-run shows the plan and changes nothing', () async {
    writeQueue();
    expect(await run(FakeDart('3.3.0'), <String>['--dry-run']), <String>[
      '$upgrade --dry-run',
      'pub add --dry-run dox_core:^3.3.0 dox_http_server:any '
          'dev:dox_builder:any dev:ioredis:any',
    ]);
    expect(file('pubspec.yaml').readAsStringSync(), pubspec);
    expect(file('pubspec.lock').readAsStringSync(), lock('3.1.1'));
    expect(file('build.yaml').readAsStringSync(), contains('dox_queue:'));
    String text = output.join('\n');
    expect(text, contains('lib/queue_provider.dart'));
    expect(text, contains('build.yaml'));
    expect(exitCode, 0);

    // 3.3 is not there: no plan
    await run(FakeDart('3.3.0', fails: 'pub add'), <String>['--dry-run']);
    expect(exitCode, 1);
    expect(output.join('\n'), isNot(contains('Then the command')));
  });

  test('says what to check by hand, only for what the app uses', () async {
    write(
      'lib/a.dart',
      '// NativeResponse\n'
          'var a = r as NativeResponse;\n'
          'var b = AppConfig(fileThreads: 2);\n'
          'var c = startServer(server: DoxHttpServer.binder);\n'
          'var d = NativeWebSocket.upgrade(r);\n',
    );
    write('lib/a.g.dart', 'NativeResponse x;');
    write('.env', 'APP_KEY=secret\nDOX_SERVER="epoll" # fast\n');
    await run(FakeDart('3.3.0'));
    String text = output.join('\n');
    expect(text, contains('lib/a.dart:2: needs DOX_SERVER=native'));
    expect(text, contains('lib/a.dart:3: fileThreads'));
    expect(text, contains('lib/a.dart:4: you can remove'));
    expect(text, contains('lib/a.dart:5: needs DOX_SERVER=native'));
    expect(text, contains('With epoll, the app'));
    expect(text, isNot(contains('lib/a.dart:1:')));
    expect(text, isNot(contains('a.g.dart')));
    expect(text, isNot(contains('secret')));
    expect(text, isNot(contains('level is now status')));

    // the second time there is nothing to check
    write('pubspec.yaml', pubspec);
    await run(FakeDart('3.3.0'));
    expect(output.join('\n'), isNot(contains('by hand')));
    expect(output.last, contains('dox_core stays at 3.3.0.'));

    for (String value in <String>['', 'dox', 'Native']) {
      write('pubspec.yaml', pubspec);
      write('pubspec.lock', lock('3.2.9'));
      write('.env', 'DOX_SERVER=$value\nAPP_NAME=x\n');
      // a character that is not UTF-8
      file('.env').writeAsBytesSync(<int>[0xE9], mode: FileMode.append);
      await run(FakeDart('3.3.0'));
      expect(output.join('\n'), isNot(contains('.env:')), reason: value);
    }
  });

  test('stops with no change for an app that it can not upgrade', () async {
    Future<void> stops(String text) async {
      exitCode = 0;
      expect(await run(FakeDart('3.3.0')), isEmpty);
      expect(exitCode, 1);
      expect(output.last, contains(text));
    }

    write('pubspec.lock', lock('2.1.0'));
    await stops('dox_core 2.1.0');
    file('pubspec.lock').deleteSync();
    await stops('dart pub get');
    write('pubspec.yaml', '${pubspec}resolution: workspace\n');
    await stops('workspace');
    write('pubspec.yaml', 'name: [\n');
    await stops('pubspec.yaml has an error');
    write('pubspec.yaml', 'name: other\n');
    await stops('No Dox app');
    file('pubspec.yaml').deleteSync();
    await stops('No Dox app');

    exitCode = 0;
    expect(await run(FakeDart('3.3.0'), <String>['--nope']), isEmpty);
    expect(exitCode, 1);
  });

  test('the command is in the CLI', () {
    expect(CommandRegistry.findCommand('project:upgrade'), isNotNull);
  });
}
