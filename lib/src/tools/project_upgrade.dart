import 'dart:convert';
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
    dynamic app = _yaml(_pubspec);
    if (app is YamlException) {
      return _fail('pubspec.yaml has an error. Correct it first.\n$app');
    }
    if (app is Map && app['resolution'] == 'workspace') {
      return _fail(
        'This app is in a pub workspace, which this command can not upgrade. '
        'Nothing changed.',
      );
    }
    Map<String, dynamic> dependencies = _dependencies(app);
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
    List<File> queueFiles = dependencies.containsKey(_queueDatabase)
        ? const <File>[]
        : _queueFiles();
    bool movesQueue = queueFiles.isNotEmpty;
    List<String> notes = <String>[
      if (movesQueue
          ? !queueFiles.any(_hasProvider)
          : !dependencies.containsKey(_queueDatabase) && _usesDatabaseQueue())
        'Make your queue provider extend DatabaseQueueProvider of the '
            'package $_queueDatabase'
            '${movesQueue ? '' : ' (add it with `dart pub add`)'}. The '
            'command did not do this, and without it no job runs.',
      if (compareVersions(before, target) < 0) ..._notes(before),
    ];
    // before any change, because the command could not write them later
    for (File file in <File>[
      ...queueFiles,
      if (_hasOldJobsBuilder()) _buildYaml,
    ]) {
      if (_isUtf8(file)) continue;
      return _fail(
        '${_name(file)} is not a UTF-8 file. Save it as UTF-8, then run this '
        'command again. Nothing changed.',
      );
    }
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
      // `pub add` would look for a package of another server on pub.dev
      List<String> names = <String>[
        for (String name in packages)
          if (!_hasServer(dependencies[name])) name,
      ];
      if (!names.contains('dox_core')) {
        print('\nThis dry run can not check if dox_core $target is available.');
      } else if (!await _dart(_checkArgs(app as Map, names))) {
        return _fail(
          'Your app can not get dox_core $target or later. It is not on '
          'pub.dev yet, or the package in the error above keeps the old '
          'version.',
        );
      }
      _printPlan(queueFiles, dependencies);
      _printNotes(notes);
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
        'package keeps the old version. '
        '`dart pub add dox_core:^$target --dry-run` shows the reason.',
      );
    }
    if (movesQueue && !await _dart(<String>['pub', 'add', _queueDatabase])) {
      return _undo(oldPubspec, oldLock, 'Could not add $_queueDatabase.');
    }

    // the versions are correct, so from here on nothing goes back
    for (File file in queueFiles) {
      await _moveQueue(file);
    }
    _renameJobsBuilder();
    String? problem;
    if (dependencies.containsKey('build_runner') &&
        !await _dart(buildRunnerBuildArgs)) {
      problem =
          'The code generator failed. Correct the errors above, then run '
          '`dox build_runner:build`.';
    } else if (!await _dart(<String>['analyze', '--no-fatal-warnings'])) {
      problem =
          '`dart analyze` found errors in your code. Correct them. An error '
          'can also be from before the upgrade.';
    }
    _printNotes(notes);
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

  /// Asks pub if the app can get [target]. The other Dox packages can have
  /// any version, because the upgrade changes them too.
  static List<String> _checkArgs(
    Map<dynamic, dynamic> app,
    List<String> names,
  ) {
    dynamic dev = app['dev_dependencies'];
    return <String>[
      'pub',
      'add',
      '--dry-run',
      for (String name in names)
        '${dev is Map && dev.containsKey(name) ? 'dev:' : ''}$name:'
            '${name == 'dox_core' ? '^$target' : 'any'}',
    ];
  }

  void _printPlan(List<File> queueFiles, Map<String, dynamic> dependencies) {
    print('\nThen the command does this:');
    if (queueFiles.isNotEmpty) {
      print('- Add $_queueDatabase, and use it in:');
      for (File file in queueFiles) {
        print('    ${_name(file)}');
      }
    }
    if (_hasOldJobsBuilder()) {
      print('- Change dox_queue:jobs to dox_builder:jobs in build.yaml');
    }
    if (dependencies.containsKey('build_runner')) {
      print('- Run build_runner');
    }
    print('- Run dart analyze');
  }

  // ---- the database queue, which moved to its own package in 3.2 ----

  static final RegExp _queueProvider = RegExp(
    r'\bextends\s+(?:\w+\.)?QueueProvider\b',
  );
  static final RegExp _queueTables = RegExp(r'\b(?:\w+\.)?QueueTables\.');
  static final RegExp _import = RegExp(r'^import\s[^;]*;', multiLine: true);
  static final RegExp _partOf = RegExp(r'^part\s+of\s', multiLine: true);
  static final RegExp _databaseDriver = RegExp(
    r'''\bQueueConfig\([^;]*\bdriver:\s*['"]database['"]''',
  );

  /// true for an app with the database queue, also with its own tables
  bool _usesDatabaseQueue() {
    for (File file in _sources(const <String>['lib', 'db'])) {
      String code = _code(file);
      if (_databaseDriver.hasMatch(code) || _queueTables.hasMatch(code)) {
        return true;
      }
    }
    return false;
  }

  static bool _hasProvider(File file) {
    return _queueProvider.hasMatch(_code(file));
  }

  /// The files to change, or none when the app has no tables for the queue.
  List<File> _queueFiles() {
    List<File> files = <File>[];
    bool hasTables = false;
    for (File file in _sources(const <String>['lib', 'db'])) {
      bool isTables = _queueTables.hasMatch(_code(file));
      if (isTables) hasTables = true;
      // a part has no imports. The note tells the user what to do.
      if (_partOf.hasMatch(_text(file))) continue;
      if (isTables || _hasProvider(file)) files.add(file);
    }
    return hasTables ? files : <File>[];
  }

  Future<void> _moveQueue(File file) async {
    String text = file
        .readAsStringSync()
        .replaceAll(_queueProvider, 'extends DatabaseQueueProvider')
        .replaceAll(_queueTables, 'QueueTables.');
    int end = _import.allMatches(text).lastOrNull?.end ?? 0;
    file.writeAsStringSync(
      text.replaceRange(
        end,
        end,
        "\nimport 'package:$_queueDatabase/$_queueDatabase.dart';",
      ),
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

  // ---- build.yaml: the job code generator moved to dox_builder in 3.2 ----

  late final File _buildYaml = File('${root.path}/build.yaml');
  static final RegExp _jobsBuilder = RegExp(r'\bdox_queue:jobs\b');

  bool _hasOldJobsBuilder() {
    return _buildYaml.existsSync() && _jobsBuilder.hasMatch(_text(_buildYaml));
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

  void _printNotes(List<String> notes) {
    if (notes.isEmpty) return;
    print('\n\x1B[33mCheck these by hand:\x1B[0m');
    for (String note in notes) {
      print('- $note');
    }
    print('All changes: https://pub.dev/packages/dox_core/changelog');
  }

  /// What a person must check, for an app that had [before]. Most lines are
  /// there only when the app uses the changed part.
  List<String> _notes(String before) {
    return <String>[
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
  }

  /// One note for each place that has [pattern].
  Iterable<String> _found(RegExp pattern, String note) sync* {
    for (File file in _sources(const <String>['lib', 'bin'])) {
      List<String> lines = const LineSplitter().convert(_text(file));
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
    ).firstMatch(_text(env));
    String value = match?.group(1) ?? '';
    if (const <String>{'', 'dox', 'native'}.contains(value.toLowerCase())) {
      return;
    }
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

  /// The text to search in, also when a character is not correct UTF-8.
  static String _text(File file) {
    return utf8.decode(file.readAsBytesSync(), allowMalformed: true);
  }

  /// The text without its comments.
  static String _code(File file) {
    return _text(file).replaceAllMapped(_stringOrComment, _withoutComment);
  }

  /// also the strings, because a string can have `//` in it
  static final RegExp _stringOrComment = RegExp(
    r"'''[\s\S]*?'''|'(?:\\.|[^'\\\n])*'"
    r'|"""[\s\S]*?"""|"(?:\\.|[^"\\\n])*"'
    r'|//.*|/\*[\s\S]*?\*/',
  );

  static String _withoutComment(Match match) {
    return match[0]!.startsWith('/') ? ' ' : match[0]!;
  }

  static bool _isUtf8(File file) {
    try {
      utf8.decode(file.readAsBytesSync());
      return true;
    } on FormatException {
      return false;
    }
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
        _hasServer(value) ||
        value.keys.every(_isVersionKey);
  }

  static bool _hasServer(dynamic value) {
    return value is Map && value.containsKey('hosted');
  }

  static bool _isVersionKey(dynamic key) => key == 'version';

  static String _major(String version) => version.split('.').first;

  /// name => value of the dependencies and the dev_dependencies
  static Map<String, dynamic> _dependencies(dynamic doc) {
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

  /// Null when there is no file, and a [YamlException] for an error in it.
  static dynamic _yaml(File file) {
    if (!file.existsSync()) return null;
    try {
      return loadYaml(file.readAsStringSync());
    } on YamlException catch (error) {
      return error;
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
