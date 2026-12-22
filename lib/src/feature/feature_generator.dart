import 'dart:io';

import '../tools/create_migration.dart';
import '../tools/make_files.dart';
import '../utils/args.dart';
import '../utils/run_script.dart';
import '../utils/utils.dart';
import 'feature_spec.dart';
import 'feature_writer.dart';

/// `dox make:feature <spec.yaml> [--dry-run]`: writes the models, migrations,
/// DTOs, controllers, routes and tests of a spec file.
///
/// It only makes new files. A file that is there stays as it is, so you can
/// change the code, add a model to the spec and run the command again.
class FeatureGenerator {
  static const String _registry = 'db/migration/migrations.dart';

  /// package => the tables that its own migration makes. A new app has the
  /// queue.
  static const Map<String, Set<String>> _packageTables = <String, Set<String>>{
    'dox_queue': <String>{'jobs', 'failed_jobs', 'job_batches'},
    'dox_permission': <String>{
      'permissions',
      'roles',
      'role_permissions',
      'user_permissions',
      'user_roles',
    },
  };

  Future<void> run(List<String> args) async {
    ParsedArgs? parsed = parseArgs(
      'make:feature',
      args,
      flags: const <String>{'dry-run'},
    );
    if (parsed == null) return;
    String? package = appPackageName();
    if (package == null || !File('lib/config/app.dart').existsSync()) {
      return _fail(
        'No Dox app found here. Run `dox make:feature` in the app folder '
        '(it needs pubspec.yaml and lib/config/app.dart).',
      );
    }
    File file = File(parsed.names.first);
    if (!file.existsSync()) return _fail('${file.path} is not there.');
    Map<String, String> created = <String, String>{};
    List<String> kept = <String>[];
    FeatureSpec spec;
    try {
      spec = FeatureSpec.parse(
        file.readAsStringSync(),
        existing: _existingModels(),
      );
      _checkPackages(spec);
      _plan(spec, FeatureWriter(package), created, kept);
    } on SpecException catch (error) {
      return _fail('${file.path}: $error');
    }
    bool migrates = created.keys.any(_isMigration);
    bool dryRun = parsed.flags.contains('dry-run');
    if (dryRun) {
      for (String path in created.keys) {
        print('create  $path');
      }
      if (migrates) {
        for (String path in <String>[_registry, 'bin/migrate.dart']) {
          bool exists = File(path).existsSync();
          if (!exists) print('create  $path');
          if (exists && path == _registry) print('change  $path');
        }
      }
    } else if (created.isNotEmpty) {
      if (!writeFiles(created)) return;
      if (migrates) {
        writeMigrationRegistry();
        writeMigrateEntry();
      }
      if (!await _format(created.keys)) return;
    }
    for (String path in kept) {
      print('keep    $path');
    }
    for (ModelSpec model in spec.models) {
      if (model.auth || model.actions.isEmpty) continue;
      print(
        '\x1B[33m${model.path} is open to everyone. For users only, set '
        '`auth: true` in ${model.name}.\x1B[0m',
      );
    }
    if (dryRun) {
      print('Dry run: nothing was written.');
    } else if (created.isNotEmpty) {
      print('Run `dox build_runner:build`, then `dart test`.');
    } else {
      print('Nothing to do: every file is there.');
    }
  }

  /// Puts each file of [spec] in [created], or in [kept] when it is there.
  void _plan(
    FeatureSpec spec,
    FeatureWriter writer,
    Map<String, String> created,
    List<String> kept,
  ) {
    DateTime time = nextMigrationTime(migrationDirectory(), DateTime.now());
    for (ModelSpec model in spec.models) {
      String name = 'create_${model.table}_table';
      String? migration = _existingMigration(name);
      if (migration == null) _checkTable(model);
      Map<String, String> files = <String, String>{
        migration ?? 'db/migration/${migrationTimestamp(time)}_$name.dart':
            writer.migration(model),
        ...writer.files(model),
      };
      if (migration == null) time = time.add(const Duration(seconds: 1));
      List<String> there = <String>[
        for (String path in files.keys)
          if (File(path).existsSync()) path,
      ];
      if (there.length < files.length) _checkKept(model, there);
      for (MapEntry<String, String> file in files.entries) {
        if (there.contains(file.key)) {
          kept.add(file.key);
        } else {
          created[file.key] = file.value;
        }
      }
    }
  }

  /// Two migrations can not make the same table.
  void _checkTable(ModelSpec model) {
    String table = model.table;
    String pubspec = File('pubspec.yaml').readAsStringSync();
    for (MapEntry<String, Set<String>> item in _packageTables.entries) {
      if (item.value.contains(table) && pubspec.contains(item.key)) {
        throw SpecException(
          '${model.name}: ${item.key} already uses the table $table. Use '
          'another model name.',
        );
      }
    }
    Directory folder = migrationDirectory();
    if (!folder.existsSync()) return;
    RegExp create = RegExp(
      '''create\\(\\s*['"]$table['"]|'''
      '''create table (if not exists )?["`]?$table\\b''',
      caseSensitive: false,
    );
    for (FileSystemEntity file in folder.listSync()) {
      if (file is! File || !create.hasMatch(file.readAsStringSync())) continue;
      throw SpecException(
        '${model.name}: ${file.path} already makes the table $table. Use '
        'another model name.',
      );
    }
  }

  /// New files next to old ones work only when the old ones have the
  /// fields of the spec. [there] has the files of [model] that exist.
  void _checkKept(ModelSpec model, List<String> there) {
    String modelFile = 'lib/app/models/${model.name}/${model.name}.model.dart';
    if (!there.contains(modelFile)) {
      for (String path in there) {
        if (_isMigration(path)) continue;
        throw SpecException(
          '$path is there, but the model ${model.name} is not. '
          'Use another model name, or move the file.',
        );
      }
    }
    for (String path in there) {
      bool isModel = path == modelFile;
      bool isCode = isModel || path.endsWith('.dto.dart');
      if (!isCode && !_isMigration(path)) continue;
      String text = File(path).readAsStringSync();
      for (String word in <String>[
        for (ParentSpec parent in model.belongsTo)
          isCode ? parent.keyVariable : parent.key,
        for (FieldSpec field in model.fields)
          isCode ? field.variable : field.name,
        if (isModel) ...<String>[
          for (ParentSpec parent in model.belongsTo) parent.variable,
          for (ModelSpec child in model.hasMany) child.plural,
        ],
      ]) {
        if (RegExp('\\b$word\\b').hasMatch(text)) continue;
        throw SpecException(
          '$path is there, but it has no $word. Add it to that file, or '
          'remove it from the spec.',
        );
      }
    }
  }

  static bool _isMigration(String path) => path.startsWith('db/migration/');

  /// The migration with this [name] and any time, Dart or SQL.
  String? _existingMigration(String name) {
    Directory folder = migrationDirectory();
    if (!folder.existsSync()) return null;
    RegExp file = RegExp('^[\\d_]+_$name\\.(dart|sql)\$');
    for (FileSystemEntity entity in folder.listSync()) {
      String last = entity.uri.pathSegments.last;
      if (entity is File && file.hasMatch(last)) return 'db/migration/$last';
    }
    return null;
  }

  /// snake name => table, of the models in `lib/app/models`
  Map<String, String> _existingModels() {
    Directory folder = Directory('lib/app/models');
    if (!folder.existsSync()) return const <String, String>{};
    RegExp table = RegExp(r'''@DoxModel\([^)]*\btable:\s*['"](\w+)['"]''');
    Map<String, String> models = <String, String>{};
    for (FileSystemEntity entity in folder.listSync()) {
      if (entity is! Directory) continue;
      String name = entity.uri.pathSegments.lastWhere(_isNotEmpty);
      File file = File('${entity.path}/$name.model.dart');
      if (!file.existsSync()) continue;
      // the ORM uses the snake name for a model with no `table`
      models[name] =
          table.firstMatch(file.readAsStringSync())?.group(1) ?? name;
    }
    return models;
  }

  static bool _isNotEmpty(String text) => text.isNotEmpty;

  /// The code must compile, so the packages that it imports must be there.
  void _checkPackages(FeatureSpec spec) {
    String pubspec = File('pubspec.yaml').readAsStringSync();
    for (String package in <String>[
      'dox_orm',
      'dox_migration',
      if (spec.models.any(_needsAuth)) 'dox_auth',
    ]) {
      if (RegExp('^\\s+$package:', multiLine: true).hasMatch(pubspec)) continue;
      throw SpecException(
        'the app does not have $package. '
        'Run `dox add ${package.substring(4)}` first.',
      );
    }
    if (spec.models.any(_needsAuth) && !_hasAuthConfig()) {
      throw const SpecException(
        'the app has no AuthConfig, which `auth: true` needs. '
        'Run `dox auth:install` first.',
      );
    }
  }

  /// With no config, AuthMiddleware answers 500 and not 401.
  bool _hasAuthConfig() {
    for (FileSystemEntity entity in Directory(
      'lib',
    ).listSync(recursive: true)) {
      if (entity is File &&
          entity.path.endsWith('.dart') &&
          entity.readAsStringSync().contains('AuthConfig(')) {
        return true;
      }
    }
    return false;
  }

  static bool _needsAuth(ModelSpec model) => model.auth;

  Future<bool> _format(Iterable<String> paths) async {
    ProcessResult result = await Process.run(dartExecutable(), <String>[
      'format',
      ...paths,
    ]);
    if (result.exitCode == 0) return true;
    _fail('Could not format the new files: ${result.stderr}');
    return false;
  }

  void _fail(String message) {
    print('\x1B[31m$message\x1B[0m');
    exitCode = 1;
  }
}
