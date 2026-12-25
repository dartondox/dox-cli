import 'dart:async';
import 'dart:io';

import 'package:dox/src/command_registry.dart';
import 'package:dox/src/tools/create_job.dart';
import 'package:dox/src/types.dart';
import 'package:test/test.dart';

/// Commands write relative to the current directory,
/// so each test runs inside its own temp dir.
void main() {
  late Directory tempDir;
  late Directory originalCwd;

  setUp(() {
    originalCwd = Directory.current;
    tempDir = Directory.systemTemp.createTempSync('dox_queue_test_');
    Directory.current = tempDir;
  });

  tearDown(() {
    exitCode = 0;
    Directory.current = originalCwd;
    tempDir.deleteSync(recursive: true);
  });

  /// run a command and return what it printed
  Future<String> run(String command, List<String> args) async {
    StringBuffer out = StringBuffer();
    await runZoned(
      () => CommandRegistry.findCommand(command)!.function(args),
      zoneSpecification: ZoneSpecification(
        print: (Zone self, ZoneDelegate parent, Zone zone, String line) {
          out.writeln(line);
        },
      ),
    );
    return out.toString();
  }

  /// run a command line like `bin/dox.dart` does
  Future<String> dox(String command, List<String> args) async {
    StringBuffer out = StringBuffer();
    await runZoned(
      () => CommandRegistry.findCommand(command)!.execute(command, args),
      zoneSpecification: ZoneSpecification(
        print: (Zone self, ZoneDelegate parent, Zone zone, String line) {
          out.writeln(line);
        },
      ),
    );
    return out.toString();
  }

  /// a fake script that writes its args to args.txt and exits with 3
  void fakeScript(String path) {
    File('${tempDir.path}/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync('''
import 'dart:io';

void main(List<String> args) {
  File('args.txt').writeAsStringSync(args.join('|'));
  exit(3);
}
''');
  }

  group('create:* aliases', () {
    test('every old name still finds the make:* command', () {
      for (String name in <String>[
        'controller',
        'middleware',
        'dto',
        'serializer',
        'model',
        'migration',
        'factory',
        'seeder',
      ]) {
        expect(
          CommandRegistry.findCommand('create:$name')?.command,
          'make:$name',
        );
        expect(
          CommandRegistry.findCommand('make:$name')?.aliases,
          contains('create:$name'),
        );
      }
    });
  });

  group('queue commands', () {
    test('missing bin/queue.dart prints how to set it up', () async {
      String out = await run('queue:work', <String>[]);
      expect(out, contains('bin/queue.dart is missing'));
      expect(out, contains('dox_queue'));
      expect(out, contains('dox make:job'));
      expect(exitCode, 1);
    });

    test('queue:work passes the flags and returns the exit code', () async {
      fakeScript('bin/queue.dart');
      await run('queue:work', <String>['--queue=a,b', '--once', '--tries=2']);
      expect(
        File('args.txt').readAsStringSync(),
        'work|--queue=a,b|--once|--tries=2',
      );
      expect(exitCode, 3);
    });

    test('each command runs its own subcommand', () async {
      fakeScript('bin/queue.dart');
      const Map<String, List<String>> cases = <String, List<String>>{
        'queue:failed': <String>[],
        'queue:retry': <String>['all'],
        'queue:forget': <String>['7'],
        'queue:flush': <String>[],
        'queue:clear': <String>['emails'],
        'queue:restart': <String>[],
        'queue:prune-failed': <String>['--hours=48'],
      };
      for (MapEntry<String, List<String>> c in cases.entries) {
        await run(c.key, c.value);
        String sub = c.key.split(':').last;
        expect(
          File('args.txt').readAsStringSync(),
          [sub, ...c.value].join('|'),
        );
      }
    });

    test('queue:prune-failed --hours 48 (with a space) works', () async {
      fakeScript('bin/queue.dart');
      await run('queue:prune-failed', <String>['--hours', '48']);
      expect(File('args.txt').readAsStringSync(), 'prune-failed|--hours=48');
    });

    test('queue:prune-failed stops on an extra word', () async {
      fakeScript('bin/queue.dart');
      String out = await run('queue:prune-failed', <String>['--hours=48', 'x']);
      expect(out, contains('Usage: queue:prune-failed [--hours=N]'));
      expect(File('args.txt').existsSync(), isFalse);
      expect(exitCode, 1);
    });

    test('every queue command passes --connection through', () async {
      fakeScript('bin/queue.dart');
      const Map<String, List<String>> cases = <String, List<String>>{
        'queue:work': <String>['--connection=db'],
        'queue:failed': <String>['--connection=db'],
        'queue:retry': <String>['7', '--connection=db'],
        'queue:forget': <String>['--connection=db', '7'],
        'queue:flush': <String>['--connection=db'],
        'queue:clear': <String>['emails', '--connection=db'],
        'queue:restart': <String>['--connection=db'],
        'queue:prune-failed': <String>['--hours=48', '--connection=db'],
        'queue:prune-batches': <String>[
          '--hours=48',
          '--unfinished=168',
          '--connection=db',
        ],
      };
      for (MapEntry<String, List<String>> c in cases.entries) {
        CommandDefinition command = CommandRegistry.findCommand(c.key)!;
        expect(command.validateArgs(c.value), isTrue, reason: c.key);
        await run(c.key, c.value);
        String sub = c.key.split(':').last;
        expect(
          File('args.txt').readAsStringSync(),
          [sub, ...c.value].join('|'),
        );
      }
    });

    test('a flag of another command is not accepted', () {
      for (String name in <String>['queue:failed', 'queue:flush']) {
        expect(
          CommandRegistry.findCommand(name)!
              .validateArgs(<String>['--hours=1']),
          isFalse,
          reason: name,
        );
      }
    });

    test('a flag that the command does not use is refused', () async {
      fakeScript('bin/queue.dart');
      const List<(String, List<String>, String)> cases =
          <(String, List<String>, String)>[
            (
              'queue:clear',
              <String>['--connection=db', '--queue=emails'],
              '--queue',
            ),
            ('queue:clear', <String>['--queue=emails'], '--queue'),
            ('queue:prune-failed', <String>['--unfinished=1'], '--unfinished'),
            ('queue:prune-batches', <String>['--queue=x'], '--queue'),
            ('queue:flush', <String>['--hours=1'], '--hours'),
            ('queue:failed', <String>['--once'], '--once'),
            ('queue:retry', <String>['7', '--queue=x'], '--queue'),
            ('queue:forget', <String>['7', '--queue=x'], '--queue'),
            ('queue:restart', <String>['--queue=x'], '--queue'),
          ];
      for (var (String command, List<String> args, String flag) in cases) {
        exitCode = 0;
        String out = await dox(command, args);
        expect(out, contains('Unknown option $flag for $command.'));
        expect(out, contains('dox help $command'));
        expect(exitCode, 1, reason: '$command $args');
        expect(File('args.txt').existsSync(), isFalse, reason: command);
      }
    });

    test('an empty argument is refused', () async {
      fakeScript('bin/queue.dart');
      for (String command in <String>['queue:clear', 'queue:retry']) {
        exitCode = 0;
        String out = await dox(command, <String>['']);
        expect(out, contains('An empty argument for $command.'));
        expect(exitCode, 1, reason: command);
        expect(File('args.txt').existsSync(), isFalse, reason: command);
      }
    });

    test('queue:prune-failed refuses a plain word', () async {
      fakeScript('bin/queue.dart');
      for (List<String> args in const <List<String>>[
        <String>['48'],
        <String>['48', '--connection=db'],
      ]) {
        exitCode = 0;
        String out = await dox('queue:prune-failed', args);
        expect(out, contains('Usage: queue:prune-failed'));
        expect(exitCode, 1);
        expect(File('args.txt').existsSync(), isFalse);
      }
    });

    test('--connection with a space works for every queue command', () async {
      fakeScript('bin/queue.dart');
      const Map<String, List<String>> cases = <String, List<String>>{
        'queue:work': <String>[],
        'queue:failed': <String>[],
        'queue:retry': <String>['7'],
        'queue:forget': <String>['7'],
        'queue:flush': <String>[],
        'queue:clear': <String>['emails'],
        'queue:restart': <String>[],
        'queue:prune-failed': <String>[],
        'queue:prune-batches': <String>[],
      };
      for (MapEntry<String, List<String>> c in cases.entries) {
        await dox(c.key, <String>[...c.value, '--connection', 'db']);
        String sub = c.key.split(':').last;
        expect(
          File('args.txt').readAsStringSync(),
          [sub, ...c.value, '--connection=db'].join('|'),
        );
      }
    });

    test('the argument count message does not count the flags', () async {
      String out = await dox('queue:retry', <String>['--connection=db']);
      expect(out, contains('Received: 0 arguments'));
      expect(exitCode, 1);
    });

    test('queue:prune-failed --hours 48 with --connection', () async {
      fakeScript('bin/queue.dart');
      await run('queue:prune-failed', <String>[
        '--connection=db',
        '--hours',
        '48',
      ]);
      expect(
        File('args.txt').readAsStringSync(),
        'prune-failed|--connection=db|--hours=48',
      );
    });

    test('queue:prune-batches runs with no flag', () async {
      fakeScript('bin/queue.dart');
      await run('queue:prune-batches', <String>[]);
      expect(File('args.txt').readAsStringSync(), 'prune-batches');
      expect(exitCode, 3);
    });

    test('queue:prune-batches joins values given with a space', () async {
      fakeScript('bin/queue.dart');
      await run('queue:prune-batches', <String>[
        '--hours',
        '48',
        '--unfinished',
        '168',
      ]);
      expect(
        File('args.txt').readAsStringSync(),
        'prune-batches|--hours=48|--unfinished=168',
      );
    });

    test('queue:prune-batches stops on an extra word', () async {
      fakeScript('bin/queue.dart');
      String out = await run('queue:prune-batches', <String>['x']);
      expect(out, contains('Usage: queue:prune-batches'));
      expect(File('args.txt').existsSync(), isFalse);
      expect(exitCode, 1);
    });

    test('help lists every flag of each queue command', () async {
      const List<String> work = <String>[
        'queue',
        'concurrency',
        'once',
        'tries',
        'timeout',
        'sleep',
        'stop-when-empty',
        'timeout-grace',
        'backoff',
        'max-jobs',
        'max-time',
        'memory',
        'max-sleep',
        'connection',
      ];
      const Map<String, List<String>> cases = <String, List<String>>{
        'queue:work': work,
        'queue:failed': <String>['connection'],
        'queue:retry': <String>['connection'],
        'queue:forget': <String>['connection'],
        'queue:flush': <String>['connection'],
        'queue:clear': <String>['connection'],
        'queue:restart': <String>['connection'],
        'queue:prune-failed': <String>['hours', 'connection'],
        'queue:prune-batches': <String>['hours', 'unfinished', 'connection'],
      };
      for (MapEntry<String, List<String>> c in cases.entries) {
        String out = await run('help', <String>[c.key]);
        List<String> listed = RegExp(
          r'^  --([a-z-]+)',
          multiLine: true,
        ).allMatches(out).map((RegExpMatch m) => m.group(1)!).toList();
        expect(listed, c.value, reason: c.key);
      }
    });

    test('argument counts', () {
      expect(
        CommandRegistry.findCommand('queue:retry')!.validateArgs(<String>[]),
        isFalse,
      );
      expect(
        CommandRegistry.findCommand('queue:forget')!
            .validateArgs(<String>['1']),
        isTrue,
      );
      expect(
        CommandRegistry.findCommand('queue:work')!
            .validateArgs(<String>['--once', '--sleep=1']),
        isTrue,
      );
    });
  });

  group('make:job', () {
    test('writes the job and bin/queue.dart', () async {
      File('pubspec.yaml').writeAsStringSync('name: my_app\n');
      expect(createJob('SendWelcomeEmail'), isTrue);
      String job = File('lib/app/jobs/send_welcome_email.job.dart')
          .readAsStringSync();
      expect(job, contains("import 'package:dox_queue/dox_queue.dart';"));
      expect(job, contains('@Job()\nclass SendWelcomeEmail extends DoxJob {'));
      expect(job, contains('  SendWelcomeEmail();'));
      expect(job, contains('await SendWelcomeEmail().dispatch();'));
      // the same file as bin/queue.dart in the app template
      expect(File('bin/queue.dart').readAsStringSync(), '''
import 'dart:io';

import 'package:dox_queue/dox_queue.dart';
import 'package:my_app/config/app.dart';

/// run queued jobs: `dart run bin/queue.dart [work] [flags]`, or `dox queue:work`.
/// - work: run jobs until Ctrl+C or SIGTERM.
/// - `failed`, `retry <id|all>`, `forget <id>`, `flush`: manage failed jobs.
Future<void> main(List<String> args) async {
  exitCode = await QueueWorker(app: appConfig).run(args);
}
''');
    });

    test(
      'keeps an existing bin/queue.dart and does not overwrite a job',
      () async {
        File('pubspec.yaml').writeAsStringSync('name: my_app\n');
        File('bin/queue.dart')
          ..createSync(recursive: true)
          ..writeAsStringSync('// mine');
        expect(createJob('SendWelcomeEmailJob'), isTrue);
        expect(File('bin/queue.dart').readAsStringSync(), '// mine');
        expect(createJob('SendWelcomeEmail'), isFalse);
      },
    );

    test('hints to add dox_queue only when it is missing', () async {
      File('pubspec.yaml').writeAsStringSync('name: my_app\n');
      String out = await run('make:job', <String>['A']);
      expect(out, contains('dart pub add dox_queue'));
      expect(out, contains('build_runner'));
      File(
        'pubspec.yaml',
      ).writeAsStringSync('name: my_app\ndependencies:\n  dox_queue: ^1.0.0\n');
      out = await run('make:job', <String>['B']);
      expect(out, isNot(contains('dart pub add')));
    });
  });

  group('schedule commands', () {
    test('missing bin/schedule.dart prints how to set it up', () async {
      String out = await run('schedule:list', <String>[]);
      expect(out, contains('bin/schedule.dart is missing'));
      expect(out, contains('dox_scheduler'));
      expect(out, contains('lib/config/schedule.dart'));
      expect(exitCode, 1);
    });

    test(
      'each command runs its subcommand and returns the exit code',
      () async {
        fakeScript('bin/schedule.dart');
        const Map<String, List<String>> cases = <String, List<String>>{
          'schedule:work': <String>[],
          'schedule:run': <String>[],
          'schedule:list': <String>[],
          'schedule:test': <String>['report'],
          'schedule:clear-cache': <String>[],
        };
        for (MapEntry<String, List<String>> c in cases.entries) {
          exitCode = 0;
          await run(c.key, c.value);
          String sub = c.key.split(':').last;
          expect(
            File('args.txt').readAsStringSync(),
            [sub, ...c.value].join('|'),
          );
          expect(exitCode, 3);
        }
      },
    );

    test('schedule:test needs a name', () {
      expect(
        CommandRegistry.findCommand('schedule:test')!.validateArgs(<String>[]),
        isFalse,
      );
    });
  });
}
