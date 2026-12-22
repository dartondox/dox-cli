import 'dart:io';

import 'package:dox/src/tools/add_package.dart';
import 'package:dox/src/tools/server_serve.dart';
import 'package:dox/src/utils/args.dart';
import 'package:dox/src/utils/versions.dart';
import 'package:yaml/yaml.dart';

/// `dox project:upgrade [--dry-run]`: moves the app to Dox 3.3 or later.
///
/// `dart pub` picks the versions, because only pub knows which versions
/// work together. When the app can not get [target], the command puts
/// `pubspec.yaml` and `pubspec.lock` back.
class ProjectUpgrade {
  /// [root] is the app folder, the current folder by default. Tests pass
  /// a fake [runner].
  ProjectUpgrade({Directory? root, DartRunner? runner})
    : root = (root ?? Directory.current).absolute,
      _runner = runner ?? DartRunner();

  final Directory root;
  final DartRunner _runner;

  /// the dox_core version that this command moves an app to
  static const String target = '3.3.0';

  static const String _queueDatabase = 'dox_queue_database';

  late final File _pubspec = File('${root.path}/pubspec.yaml');
  late final File _lock = File('${root.path}/pubspec.lock');

  Future<void> run(List<String> args) async {
    ParsedArgs? parsed = parseArgs(
      'project:upgrade',
      args,
      flags: const <String>{'dry-run'},
      names: 0,
    );
    if (parsed == null) return;
    Map<String, dynamic> dependencies = _dependencies();
    if (!dependencies.containsKey('dox_core')) {
      return _fail(
        'No Dox app found here. Run `dox project:upgrade` in the folder of '
        'your app.',
      );
    }
    String? before = _locked('dox_core');
    if (before == null) {
      return _fail(
        'There is no version of dox_core in pubspec.lock. Run '
        '`dart pub get`, then run this command again.',
      );
    }
    if (_major(before) != _major(target)) {
      return _fail(
        'Your app has dox_core $before. This command upgrades only an app '
        'with Dox ${_major(target)}.',
      );
    }
    List<String> packages = <String>[
      for (MapEntry<String, dynamic> entry in dependencies.entries)
        if (_isDox(entry.key) && _isHosted(entry.value)) entry.key,
    ];
    bool movesQueue =
        !dependencies.containsKey(_queueDatabase) && _queueFiles().isNotEmpty;
    // dox_core from a path or git: its version is not for pub to change
    List<String> upgrade = <String>[
      'pub',
      'upgrade',
      '--major-versions',
      '--tighten',
      ...packages,
    ];

    if (parsed.flags.contains('dry-run')) {
      if (packages.isNotEmpty &&
          !await _dart(<String>[...upgrade, '--dry-run'])) {
        return _fail('`dart pub upgrade` failed, see the error above.');
      }
      _printPlan(movesQueue);
      _printNotes(before);
      print('\nThis was a dry run. Nothing changed.');
      return;
    }

    String oldPubspec = _pubspec.readAsStringSync();
    String oldLock = _lock.readAsStringSync();
    if (packages.isNotEmpty && !await _dart(upgrade)) {
      return _undo(
        oldPubspec,
        oldLock,
        '`dart pub upgrade` failed, see the error above.',
      );
    }
    String after = _locked('dox_core') ?? before;
    if (_major(after) != _major(target)) {
      return _undo(
        oldPubspec,
        oldLock,
        'pub picked dox_core $after, which this version of the dox CLI does '
        'not know. Run `dox update`, then try again.',
      );
    }
    if (compareVersions(after, target) < 0) {
      return _undo(
        oldPubspec,
        oldLock,
        'The newest dox_core that your app can get is $after, but this '
        'upgrade needs $target or later. It is not on pub.dev yet, or a '
        'package in pubspec.yaml keeps the old version. '
        '`dart pub outdated` shows which one.',
      );
    }
    if (movesQueue && !await _dart(<String>['pub', 'add', _queueDatabase])) {
      return _undo(oldPubspec, oldLock, 'Could not add $_queueDatabase.');
    }

    // the versions are correct, so from here on nothing goes back
    if (movesQueue) await _moveQueue();
    _renameJobsBuilder();
    String? problem;
    if (dependencies.containsKey('build_runner') &&
        !await _dart(buildRunnerBuildArgs)) {
      problem =
          'The code generator failed. Correct the errors above, then run '
          '`dox build_runner:build`.';
    } else if (!await _dart(<String>['analyze', '--no-fatal-warnings'])) {
      problem = 'The new version shows errors in your code. Correct them.';
    }
    _printNotes(before);
    print('');
    if (problem != null) {
      return _fail('dox_core is now $after (before: $before). $problem');
    }
    String done = after == before
        ? 'dox_core stays at $after.'
        : 'Upgraded dox_core from $before to $after.';
    print('\x1B[32m$done\x1B[0m Next: run your tests with `dart test`.');
  }

  /// Puts the versions back and stops.
  Future<void> _undo(String pubspec, String lock, String message) async {
    _pubspec.writeAsStringSync(pubspec);
    _lock.writeAsStringSync(lock);
    // .dart_tool/package_config.json has the new versions. The old ones
    // are in the cache, so this also works after a network error.
    await _dart(<String>['pub', 'get', '--offline']);
    _fail('$message Your pubspec.yaml and pubspec.lock are as before.');
  }

  void _printPlan(bool movesQueue) {
    print('\nThen the command does this:');
    if (movesQueue) {
      print('- Add $_queueDatabase, and use it in:');
      for (File file in _queueFiles()) {
        print('    ${_name(file)}');
      }
    }
    if (_hasOldJobsBuilder()) {
      print('- Change dox_queue:jobs to dox_builder:jobs in build.yaml');
    }
    if (_dependencies().containsKey('build_runner')) {
      print('- Run build_runner');
    }
    print('- Run dart analyze');
    print('It stops and changes nothing if dox_core $target is not available.');
  }

  // ---- the database queue, which moved to its own package in 3.2 ----

  static final RegExp _queueProvider = RegExp(r'\bextends\s+QueueProvider\b');
  static final RegExp _queueImport = RegExp(
    r'''^import\s+['"]package:dox_queue/dox_queue\.dart['"];''',
    multiLine: true,
  );

  /// The files to change, or none when the app has no tables for the queue.
  List<File> _queueFiles() {
    List<File> tables = <File>[];
    List<File> providers = <File>[];
    for (File file in _sources(const <String>['lib', 'db'])) {
      String text = file.readAsStringSync();
      if (!_queueImport.hasMatch(text)) continue;
      if (text.contains('QueueTables.')) {
        tables.add(file);
      } else if (_queueProvider.hasMatch(text)) {
        providers.add(file);
      }
    }
    return tables.isEmpty ? tables : <File>[...providers, ...tables];
  }

  Future<void> _moveQueue() async {
    for (File file in _queueFiles()) {
      String text = file.readAsStringSync();
      Match old = _queueImport.firstMatch(text)!;
      file.writeAsStringSync(
        text
            .replaceRange(
              old.end,
              old.end,
              "\nimport 'package:$_queueDatabase/$_queueDatabase.dart';",
            )
            .replaceAll(_queueProvider, 'extends DatabaseQueueProvider'),
      );
      // only the analyzer knows if the old import still has a use
      await _dart(<String>[
        'fix',
        '--apply',
        '--code=unused_import',
        _name(file),
      ]);
      print('Changed ${_name(file)}');
    }
  }

  // ---- build.yaml: the job code generator moved to dox_builder in 3.2 ----

  late final File _buildYaml = File('${root.path}/build.yaml');
  static final RegExp _jobsBuilder = RegExp(r'\bdox_queue:jobs\b');

  bool _hasOldJobsBuilder() {
    return _buildYaml.existsSync() &&
        _jobsBuilder.hasMatch(_buildYaml.readAsStringSync());
  }

  void _renameJobsBuilder() {
    if (!_hasOldJobsBuilder()) return;
    _buildYaml.writeAsStringSync(
      _buildYaml.readAsStringSync().replaceAll(
        _jobsBuilder,
        'dox_builder:jobs',
      ),
    );
    print('Changed build.yaml');
  }

  // ---- what the command can not change ----

  /// Prints what a person must check, for an app that had [before]. Most
  /// lines are there only when the app uses the changed part.
  void _printNotes(String before) {
    if (compareVersions(before, target) >= 0) return;
    List<String> notes = <String>[
      'The default server is now dox_http_server. To go back to the native '
          'server, set DOX_SERVER=native.',
      'A request with no Host header gets 400. Make sure that your health '
          'check sends one.',
      ..._found(
        RegExp(r'\b(?:NativeResponse|NativeWebSocket)\b'),
        'needs DOX_SERVER=native. For a WebSocket, use Route.websocket or '
        'upgradeWebSocket.',
      ),
      ..._found(
        RegExp(r'\bfileThreads\s*:'),
        'fileThreads has an effect only with DOX_SERVER=native.',
      ),
      ..._found(
        RegExp(r'\bDoxHttpServer\.binder\b'),
        'you can remove this server argument. It is the default now.',
      ),
      ..._wrongServer(),
      if (compareVersions(before, '3.2.0') < 0) ...<String>[
        'The JSON logs have new names: level is now status, and name is now '
            'logger.name. Check your log parsers.',
        if (File('${root.path}/bin/schedule.dart').existsSync())
          'The scheduler does not run queue jobs. Start a queue worker with '
              'bin/queue.dart.',
        ..._found(
          RegExp(r'\bmaxConnectionAge\s*:'),
          'maxConnectionAge is now the real age of a connection. For the '
          'idle time, use idleTimeout.',
        ),
      ],
    ];
    print('\n\x1B[33mCheck these by hand:\x1B[0m');
    for (String note in notes) {
      print('- $note');
    }
    print('All changes: https://pub.dev/packages/dox_core/changelog');
  }

  /// One note for each place that has [pattern].
  Iterable<String> _found(RegExp pattern, String note) sync* {
    for (File file in _sources(const <String>['lib', 'bin'])) {
      List<String> lines = file.readAsLinesSync();
      for (int i = 0; i < lines.length; i++) {
        if (lines[i].trimLeft().startsWith('//')) continue;
        if (pattern.hasMatch(lines[i])) yield '${_name(file)}:${i + 1}: $note';
      }
    }
  }

  /// The app does not start with another value.
  Iterable<String> _wrongServer() sync* {
    File env = File('${root.path}/.env');
    if (!env.existsSync()) return;
    // not `\s`, which would go on to the value of the next line
    RegExpMatch? match = RegExp(
      r'''^[ \t]*(?:export[ \t]+)?DOX_SERVER[ \t]*=[ \t]*["']?([^"'#\s]*)''',
      multiLine: true,
    ).firstMatch(env.readAsStringSync());
    String value = match?.group(1) ?? '';
    if (const <String>{'', 'dox', 'native'}.contains(value)) return;
    yield '.env: DOX_SERVER can be only dox or native. With $value, the app '
        'does not start.';
  }

  // ---- helpers ----

  /// The Dart files in [folders], without the generated ones, by path.
  List<File> _sources(List<String> folders) {
    List<File> files = <File>[
      for (String folder in folders)
        if (Directory('${root.path}/$folder').existsSync())
          for (FileSystemEntity entity in Directory(
            '${root.path}/$folder',
          ).listSync(recursive: true, followLinks: false))
            if (entity is File &&
                entity.path.endsWith('.dart') &&
                !entity.path.endsWith('.g.dart'))
              entity,
    ];
    files.sort(_byPath);
    return files;
  }

  static int _byPath(File a, File b) => a.path.compareTo(b.path);

  /// the path from the app folder, with `/`
  String _name(File file) {
    return file.path.substring(root.path.length + 1).replaceAll(r'\', '/');
  }

  static bool _isDox(String package) {
    return package.startsWith('dox_') || package == 'ioredis';
  }

  /// false for a package from a path, git or the SDK
  static bool _isHosted(dynamic value) {
    return value is! Map ||
        value.containsKey('hosted') ||
        value.keys.every(_isVersionKey);
  }

  static bool _isVersionKey(dynamic key) => key == 'version';

  static String _major(String version) => version.split('.').first;

  /// name => value of the dependencies and the dev_dependencies
  Map<String, dynamic> _dependencies() {
    dynamic doc = _yaml(_pubspec);
    return <String, dynamic>{
      if (doc is Map)
        for (String key in const <String>['dependencies', 'dev_dependencies'])
          if (doc[key] is Map)
            for (MapEntry<dynamic, dynamic> entry in (doc[key] as Map).entries)
              '${entry.key}': entry.value,
    };
  }

  /// the version of [package] in pubspec.lock
  String? _locked(String package) {
    dynamic doc = _yaml(_lock);
    dynamic packages = doc is Map ? doc['packages'] : null;
    dynamic entry = packages is Map ? packages[package] : null;
    return entry is Map ? entry['version'] as String? : null;
  }

  static dynamic _yaml(File file) {
    if (!file.existsSync()) return null;
    try {
      return loadYaml(file.readAsStringSync());
    } on YamlException {
      return null;
    }
  }

  Future<bool> _dart(List<String> args) async {
    print('\x1B[2m> dart ${args.join(' ')}\x1B[0m');
    return await _runner.run(args, root.path) == 0;
  }

  void _fail(String message) {
    print('\x1B[31m$message\x1B[0m');
    exitCode = 1;
  }
}
