import 'dart:convert';
import 'dart:io';

import 'package:yaml/yaml.dart';

import '../utils/utils.dart';
import 'class_scan.dart';
import 'route_list.dart';

/// `dox describe [part] [--model=<name>] [--pretty]`: prints the app as
/// JSON, so an AI agent sees the whole app with one command.
///
/// - The models come from `lib/generated/describe.g.json`, which
///   dox_builder writes.
/// - The routes and their shapes come from a script that runs in the app,
///   like `dox route:list`. The other parts only read files.
///
/// Only JSON goes to stdout. When the routes or the models do not load,
/// that part is null, the reason is on stderr and the exit code is 1.
class Describe {
  Describe({StringSink? err, RouteList? routes})
    : _err = err ?? stderr,
      _routes = routes ?? RouteList(err: err);

  final StringSink _err;
  final RouteList _routes;

  /// The version of the JSON. Raise it when a key changes its meaning or
  /// goes away, not for a new key.
  static const int format = 1;

  static const List<String> parts = <String>[
    'routes',
    'models',
    'packages',
    'migrations',
  ];

  /// written by dox_builder
  static const String modelsFile = 'lib/generated/describe.g.json';

  static const String _usage =
      'Usage: dox describe [routes|models|packages|migrations] '
      '[--model=<name>] [--pretty]';

  /// Prints the JSON for [args]. An error, like a file that does not open,
  /// goes to stderr, so stdout never has other text than JSON.
  Future<void> run(List<String> args) async {
    try {
      await _run(args);
    } on Exception catch (error) {
      _fail('Could not describe the app: $error');
    }
  }

  Future<void> _run(List<String> args) async {
    bool pretty = false;
    String? model;
    String? part;
    for (String arg in args) {
      if (arg == '--pretty') {
        pretty = true;
      } else if (arg.startsWith('--model=') && arg.length > 8) {
        model = arg.substring(8);
      } else if (part == null && parts.contains(arg)) {
        part = arg;
      } else {
        return _fail('Unknown option: $arg. $_usage');
      }
    }
    if (model != null) {
      if (part != null && part != 'models') {
        return _fail('--model works only with the models. $_usage');
      }
      part = 'models';
    }
    String? app = appPackageName();
    if (app == null || !File('lib/config/app.dart').existsSync()) {
      return _fail(
        'No Dox app found here. Run `dox describe` in the app folder '
        '(it needs pubspec.yaml and lib/config/app.dart).',
      );
    }

    Map<String, dynamic> json = <String, dynamic>{
      'dox': <String, dynamic>{
        'describe': format,
        'app': app,
        if (part == null || part == 'models' || part == 'routes')
          ..._state(models: part != 'routes'),
      },
    };
    if (part == null || part == 'packages') json['packages'] = _packages();
    if (part == null || part == 'routes') {
      json.addAll(
        await readRoutes('describe') ?? <String, dynamic>{'routes': null},
      );
    }
    if (part == null || part == 'models') {
      if (_modelsAreMissing()) {
        _fail(
          'The models are missing, because there is no $modelsFile. '
          'Run `dox build_runner:build` and correct its errors. '
          'The file needs dox_builder 3.3.0 or later.',
        );
        json['models'] = null;
      } else {
        List<dynamic>? models = _models(model);
        // no model with that name: there is nothing to print
        if (models == null && model != null) return;
        json['models'] = models;
      }
    }
    if (part == null || part == 'migrations') {
      json['migrations'] = _migrations();
    }
    print(
      pretty
          ? const JsonEncoder.withIndent('  ').convert(json)
          : jsonEncode(json),
    );
  }

  /// If the generated files are older than the code.
  /// With [models], also if the models are missing.
  Map<String, dynamic> _state({required bool models}) {
    if (!(models && _modelsAreMissing()) && !_isStale()) {
      return const <String, dynamic>{'stale': false};
    }
    return const <String, dynamic>{
      'stale': true,
      'hint':
          'The models and the shapes can be old. '
          'Run `dox build_runner:build`, then this command again.',
    };
  }

  /// True when a source file changed after the last build. A build writes
  /// its asset graph each time, but a generated file only when it changes.
  bool _isStale() {
    DateTime? built;
    for (String path in <String>[
      modelsFile,
      'lib/generated/openapi.g.dart',
      '.dart_tool/build/asset_graph.json',
    ]) {
      File file = File(path);
      if (!file.existsSync()) continue;
      DateTime date = file.lastModifiedSync();
      if (built == null || date.isAfter(built)) built = date;
    }
    if (built == null) return true;
    for (File file in _sources()) {
      if (file.lastModifiedSync().isAfter(built)) return true;
    }
    return _hasDeletedModel();
  }

  /// True when [modelsFile] has a model of a file that is not there now.
  bool _hasDeletedModel() {
    File file = File(modelsFile);
    if (!file.existsSync()) return false;
    for (RegExpMatch match in RegExp(
      r'"file":\s*"([^"]+)"',
    ).allMatches(file.readAsStringSync())) {
      if (!File(match.group(1)!).existsSync()) return true;
    }
    return false;
  }

  /// The Dart files of `lib/` that no builder made, in a stable order.
  List<File> _sources() {
    List<File> files = <File>[
      for (FileSystemEntity entity in Directory(
        'lib',
      ).listSync(recursive: true))
        if (entity is File &&
            entity.path.endsWith('.dart') &&
            !entity.path.endsWith('.g.dart'))
          entity,
    ];
    files.sort(_byPath);
    return files;
  }

  static int _byPath(FileSystemEntity a, FileSystemEntity b) {
    return a.path.compareTo(b.path);
  }

  /// The `routes` and the `schemas` of the app, or null when they do not
  /// load. Then the reason is on stderr, for [command], and the exit code
  /// is 1.
  Future<Map<String, dynamic>?> readRoutes(String command) async {
    LoadedRoutes? loaded = await _routes.load(command, docs: true);
    if (loaded == null) return null;
    Map<String, String> files = _classFiles();
    List<Map<String, dynamic>> routes = <Map<String, dynamic>>[];
    for (RouteRow row in loaded.rows) {
      String handler = _handler(row);
      routes.add(<String, dynamic>{
        ...row.toJson(),
        'handler': handler,
        ...row.shape,
        'file': ?files[handler.split('.').first],
      });
    }
    // the schemas are at the top here, not in `components` like in OpenAPI
    String text = jsonEncode(<String, dynamic>{
      'routes': routes,
      'schemas': loaded.schemas,
    }).replaceAll(r'"$ref":"#/components/schemas/', r'"$ref":"#/schemas/');
    return jsonDecode(text) as Map<String, dynamic>;
  }

  /// `UserController.index`. A route like `users.index` only knows `index`,
  /// so the class comes from the docs of the route.
  String _handler(RouteRow row) {
    String? operation = row.operation;
    if (operation == null || row.handler.contains('.')) return row.handler;
    // `Route.resource` gives the second route of a method the end `_patch`
    String name = operation.replaceFirst(
      RegExp('_${row.method.toLowerCase()}\$'),
      '',
    );
    return name.endsWith('.${row.handler}') ? name : row.handler;
  }

  /// class name => its file. A name in two files is left out, because the
  /// file can be the wrong one.
  Map<String, String> _classFiles() {
    RegExp declaration = RegExp(r'\bclass\s+(\w+)');
    Map<String, String> files = <String, String>{};
    Set<String> twice = <String>{};
    for (File file in _sources()) {
      String text = stripCommentsAndStrings(file.readAsStringSync());
      for (RegExpMatch match in declaration.allMatches(text)) {
        String name = match.group(1)!;
        if (files.containsKey(name)) twice.add(name);
        files[name] = _slashes(file.path);
      }
    }
    for (String name in twice) {
      files.remove(name);
    }
    return files;
  }

  /// The models, or only the ones with the name [only]. Null after an error.
  List<dynamic>? _models(String? only) {
    File file = File(modelsFile);
    List<dynamic> models = const <dynamic>[];
    if (file.existsSync()) {
      try {
        Map<String, dynamic> json =
            jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
        models = json['models'] as List<dynamic>;
      } on Object {
        _fail(
          '$modelsFile is not a file that dox_builder made. '
          'Run `dox build_runner:build`.',
        );
        return null;
      }
    }
    if (only == null) return models;
    // two models in different files can have one name
    List<dynamic> found = <dynamic>[
      for (Object? model in models)
        if ((model as Map<String, dynamic>)['name'] == only) model,
    ];
    if (found.isNotEmpty) return found;
    _fail('No model has the name $only.');
    return null;
  }

  /// True when the app has models, but no [modelsFile]. A build with an
  /// error deletes the file.
  bool _modelsAreMissing() {
    if (File(modelsFile).existsSync()) return false;
    for (File file in _sources()) {
      if (file.readAsStringSync().contains('@DoxModel')) return true;
    }
    return false;
  }

  /// The lock file of the app. In a pub workspace it is in a folder above.
  File? _lockFile() {
    Directory folder = Directory.current;
    while (true) {
      File file = File('${folder.path}/pubspec.lock');
      if (file.existsSync()) return file;
      if (folder.parent.path == folder.path) return null;
      folder = folder.parent;
    }
  }

  /// The Dox packages of the app and their versions.
  List<Map<String, String>> _packages() {
    File? lock = _lockFile();
    if (lock == null) return const <Map<String, String>>[];
    Object? yaml = loadYaml(lock.readAsStringSync());
    Object? packages = yaml is Map ? yaml['packages'] : null;
    if (packages is! Map) return const <Map<String, String>>[];
    return <Map<String, String>>[
      for (MapEntry<dynamic, dynamic> entry in packages.entries)
        if ('${entry.key}'.startsWith('dox_') || entry.key == 'ioredis')
          <String, String>{
            'name': '${entry.key}',
            'version': '${(entry.value as Map<dynamic, dynamic>)['version']}',
          },
    ];
  }

  /// The files in `db/migration`, in the order that they run.
  List<Map<String, String>> _migrations() {
    Directory folder = Directory('db/migration');
    if (!folder.existsSync()) return const <Map<String, String>>[];
    // each .sql file is a migration. A Dart one starts with its date, and
    // `migrations.dart` is the list of them.
    RegExp name = RegExp(r'^(?:\d{4}_.*\.(dart)|.*\.(sql))$');
    List<FileSystemEntity> entities = folder.listSync()..sort(_byPath);
    List<Map<String, String>> files = <Map<String, String>>[];
    for (FileSystemEntity entity in entities) {
      String file = _slashes(entity.path).split('/').last;
      RegExpMatch? match = name.firstMatch(file);
      if (entity is! File || match == null) continue;
      files.add(<String, String>{
        'file': file,
        'kind': match.group(1) ?? match.group(2)!,
      });
    }
    return files;
  }

  String _slashes(String path) {
    return path.replaceAll(r'\', '/');
  }

  void _fail(String message) {
    _err.writeln(message);
    exitCode = 1;
  }
}
