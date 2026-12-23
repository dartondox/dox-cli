import 'dart:io';

import '../tools/create_migration.dart';
import '../tools/make_files.dart';
import '../utils/args.dart';
import '../utils/run_script.dart';
import '../utils/utils.dart';
import 'feature_spec.dart';
import 'feature_writer.dart';
import '../utils/build_hint.dart';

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
    'dox_notification': <String>{'notifications'},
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
    List<String> notes = <String>[];
    FeatureSpec spec;
    try {
      spec = FeatureSpec.parse(
        file.readAsStringSync(),
        existing: _existingModels(),
      );
      _checkPackages(spec);
      _checkKeys(spec);
      _plan(spec, FeatureWriter(package), created, kept, notes);
    } on SpecException catch (error) {
      return _fail('${file.path}: $error');
    } on FileSystemException catch (error) {
      return _fail('Could not read ${error.path}: ${error.message}');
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
      notes.add(
        '${model.path} is open to everyone. For users only, set '
        '`auth: true` in ${model.name}.',
      );
    }
    for (String note in notes) {
      print('\x1B[33m$note\x1B[0m');
    }
    if (dryRun) {
      print('Dry run: nothing was written.');
    } else if (created.isNotEmpty) {
      String migrate = migrates ? '`dox migrate`, then ' : '';
      if (isBuildRunnerRunning()) {
        print(
          'build_runner runs now, so do not start a second build. When the '
          'generated files are there, run $migrate`dart test`.',
        );
      } else {
        String next = migrates ? ', then `dox migrate`' : '';
        print('Run `dox build_runner:build`$next, then `dart test`.');
      }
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
    List<String> notes,
  ) {
    Set<ModelSpec> newModels = <ModelSpec>{};
    DateTime time = nextMigrationTime(migrationDirectory(), DateTime.now());
    for (ModelSpec model in spec.models) {
      String name = 'create_${model.table}_table';
      bool isNew = !File(_modelFile(model)).existsSync();
      if (isNew) newModels.add(model);
      String? migration = _existingMigration(name);
      if (migration == null) {
        _checkPackageTable(model);
        migration = _migrationOf(model.table);
        if (migration != null && isNew) {
          throw SpecException(
            '${model.name}: $migration already makes the table '
            '${model.table}. Use another model name.',
          );
        }
        if (migration == null && !isNew) {
          // a second CREATE TABLE would stop each migration after it
          notes.add(
            'No migration for the table ${model.table} was found. If the '
            'database does not have it, make one.',
          );
        }
      }
      Map<String, String> files = <String, String>{
        if (migration != null)
          migration: ''
        else if (isNew)
          'db/migration/${migrationTimestamp(time)}_$name.dart': writer
              .migration(model),
        ...writer.files(model),
      };
      if (migration == null) time = time.add(const Duration(seconds: 1));
      for (MapEntry<String, String> file in files.entries) {
        if (File(file.key).existsSync()) {
          kept.add(file.key);
        } else {
          created[file.key] = file.value;
        }
      }
      if (created.containsKey(_controllerFile(model.name)) && model.writes) {
        notes.addAll(_passwordNotes(model));
      }
    }
    Set<ModelSpec> linked = <ModelSpec>{
      ...newModels,
      for (ModelSpec model in spec.models)
        if (!newModels.contains(model) && _hasNewParent(model)) model,
    };
    for (ModelSpec model in spec.models) {
      Iterable<String> paths = writer.files(model).keys;
      bool isPart = paths.any(created.containsKey);
      if (newModels.contains(model)) {
        for (String path in paths) {
          if (!kept.contains(path)) continue;
          throw SpecException(
            '$path is there, but the model ${model.name} is not. '
            'Use another model name, or move the file.',
          );
        }
        _checkOldMigration(model, kept);
        notes.addAll(_missingParentChecks(model, writer, linked));
        continue;
      }
      if (isPart || model.children.any(newModels.contains)) {
        _checkColumns(model);
      }
      if (isPart) _checkOldCode(model, kept, newModels);
      notes.addAll(_missingLines(model, spec, writer, created, linked));
      notes.addAll(_missingParentChecks(model, writer, linked));
    }
  }

  /// true when the code of [model] does not have one of its parents yet
  static bool _hasNewParent(ModelSpec model) {
    String text = File(_modelFile(model)).readAsStringSync();
    for (ParentSpec parent in model.belongsTo) {
      if (!_hasWord(text, parent.keyVariable)) return true;
    }
    return false;
  }

  static String _dtoFile(String name) {
    return 'lib/app/dtos/save_$name/save_$name.dto.dart';
  }

  static String _controllerFile(String name) {
    return 'lib/app/http/controllers/$name.controller.dart';
  }

  static String _modelFile(ModelSpec model) {
    return 'lib/app/models/${model.name}/${model.name}.model.dart';
  }

  Iterable<String> _passwordNotes(ModelSpec model) {
    return <String>[
      for (FieldSpec field in model.fields)
        if (field.dartType == 'String' &&
            RegExp(r'(^|_)password$').hasMatch(field.name))
          '${model.name}.${field.name} is saved as plain text. Use '
              '`await Hash.makeAsync(...)` in the controller'
              '${field.isHidden ? '' : ', and add `hidden` to the field'}.',
    ];
  }

  /// What the files of [model], which are there, need for the new models
  /// and for a change in the spec. [linked] has the models with a parent
  /// that is not in their code yet.
  Iterable<String> _missingLines(
    ModelSpec model,
    FeatureSpec spec,
    FeatureWriter writer,
    Map<String, String> created,
    Set<ModelSpec> linked,
  ) sync* {
    String path = _modelFile(model);
    // a model that no route writes has no DTO, and its controller does not
    // name the columns
    bool hasDto = File(_dtoFile(model.name)).existsSync();
    String text = File(path).readAsStringSync();
    for (FieldSpec field in model.fields) {
      if (_hasWord(text, field.variable)) continue;
      yield '$path has no ${field.variable}. Add it there'
          '${hasDto ? ', in the DTO and in the controller' : ''}, and make a '
          'migration for the column.';
    }
    for (ParentSpec parent in model.belongsTo) {
      if (_hasWord(text, parent.keyVariable)) continue;
      List<String> failing = <String>[
        for (ModelSpec user in spec.models)
          if (_readsColumn(user, model, parent, created)) user.name,
      ];
      yield <String>[
        if (hasDto)
          'Add this to $path, and ${parent.keyVariable} to the DTO and the '
              'controller:'
        else
          'Add this to $path:',
        '${writer.modelImport(parent.name)}\n',
        '${writer.key(parent)}\n',
        writer.parentRelation(parent),
        'Make a migration that adds the column to ${model.table}:',
        writer.keyColumn(parent),
        if (!parent.isNullable)
          'Add ${parent.key} to each ${model.name} that a test makes, also in '
              'the tests of other models.',
        if (failing.isNotEmpty)
          'Until then, the tests of ${failing.join(' and ')} fail.',
      ].join('\n');
    }
    for (ModelSpec child in model.hasMany) {
      if (_hasWord(text, child.plural)) continue;
      yield 'Add this to $path:\n${writer.modelImport(child.name)}\n\n'
          '${writer.relation(model, child)}';
    }
    File routes = File('lib/routes/${model.name}.dart');
    if (routes.existsSync()) {
      String code = routes.readAsStringSync();
      if (model.auth && !code.contains('AuthMiddleware')) {
        String test = 'test/${model.name}_test.dart';
        String after = File(test).existsSync()
            ? '\nThen delete $test and run this command again, because the '
                  'old test has no user.'
            : '';
        yield _hasWord(code, 'middleware')
            ? '${routes.path} has middleware, but no AuthMiddleware. If '
                  '${model.path} is open to everyone, add AuthMiddleware() '
                  'there.$after'
            : '${model.path} is still open to everyone. Add this import to '
                  '${routes.path}:\n${FeatureWriter.authImport}\n'
                  'and this to the class:\n${FeatureWriter.authGetter}$after';
      }
      for (String action in model.actions) {
        if (_hasWord(code, action)) continue;
        yield '${routes.path} has no route for $action. Add it there and in '
            'the controller.';
      }
    }
    File controller = File(_controllerFile(model.name));
    if (!model.auth && controller.existsSync()) {
      String code = controller.readAsStringSync();
      for (String relation in <String>[
        for (ParentSpec parent in model.belongsTo)
          if (parent.model?.auth ?? false) parent.variable,
        for (ModelSpec child in model.hasMany)
          if (child.auth) child.plural,
      ]) {
        if (!code.contains(".preload('$relation')")) continue;
        yield '${controller.path} shows $relation to everyone, but they need '
            "a user. Remove .preload('$relation') there.";
      }
    }
    yield* _missingChecks(
      model.name,
      writer.newDeleteChecks(
        model.name,
        model.variable,
        model.children,
        linked,
      ),
    );
  }

  /// True when the new tests of [user] run code that needs the column of
  /// [parent] in the table of [child]. Tests that make no rows do not.
  static bool _readsColumn(
    ModelSpec user,
    ModelSpec child,
    ParentSpec parent,
    Map<String, String> created,
  ) {
    String? code = created[_controllerFile(user.name)];
    if (code == null || user.auth || user.needsExisting) return false;
    if (user == parent.model && code.contains(".preload('${child.plural}')")) {
      return true;
    }
    return RegExp("\\b${child.className}\\(\\)\\.where(In)?\\('${parent.key}'")
        .hasMatch(code);
  }

  /// The same for a parent of [model] that is only in the app.
  Iterable<String> _missingParentChecks(
    ModelSpec model,
    FeatureWriter writer,
    Set<ModelSpec> linked,
  ) sync* {
    for (ParentSpec parent in model.belongsTo) {
      if (parent.model != null) continue;
      yield* _missingChecks(
        parent.name,
        writer.newDeleteChecks(parent.name, parent.variable, <ModelSpec>[
          model,
        ], linked),
      );
    }
  }

  Iterable<String> _missingChecks(String name, String checks) sync* {
    File controller = File(_controllerFile(name));
    if (checks.isEmpty || !controller.existsSync()) return;
    String code = controller.readAsStringSync();
    if (!code.contains('.delete()')) return;
    // the checks of the other children can be there already
    String plain = _plain(code);
    bool isMissing = false;
    for (RegExpMatch check in RegExp(
      r'await .+\.count\(\)',
    ).allMatches(checks)) {
      if (!plain.contains(_plain(check[0]!))) isMissing = true;
    }
    if (!isMissing) return;
    yield 'Add this to ${controller.path}, before the delete. Without it, a '
        'delete of a row with children answers 500:\n$checks';
  }

  /// [code] without what `dart format` can change
  static String _plain(String code) => code.replaceAll(RegExp(r'[\s,]'), '');

  static bool _hasWord(String text, String word) {
    return RegExp('\\b$word\\b').hasMatch(text);
  }

  /// A package and the app can not make the same table.
  void _checkPackageTable(ModelSpec model) {
    String pubspec = File('pubspec.yaml').readAsStringSync();
    for (MapEntry<String, Set<String>> item in _packageTables.entries) {
      if (item.value.contains(model.table) && pubspec.contains(item.key)) {
        throw SpecException(
          '${model.name}: ${item.key} already uses the table ${model.table}. '
          'Use another model name.',
        );
      }
    }
  }

  /// The migration that makes [table], with any file name.
  String? _migrationOf(String table) {
    Directory folder = migrationDirectory();
    if (!folder.existsSync()) return null;
    RegExp create = RegExp(
      '''create\\(\\s*['"]$table['"]|'''
      '''create table (if not exists )?["`]?$table\\b''',
      caseSensitive: false,
    );
    for (FileSystemEntity file in folder.listSync()) {
      if (file is File && create.hasMatch(file.readAsStringSync())) {
        return 'db/migration/${file.uri.pathSegments.last}';
      }
    }
    return null;
  }

  /// The tests make rows of [model], so the spec must have each column.
  void _checkColumns(ModelSpec model) {
    String path = _modelFile(model);
    Set<String> known = <String>{
      'createdAt',
      'updatedAt',
      'deletedAt',
      for (ParentSpec parent in model.belongsTo) parent.keyVariable,
      for (FieldSpec field in model.fields) field.variable,
    };
    RegExp column = RegExp(r'@Column\([^)]*\)\s*[^;=]*?(\w+)\s*[;=]');
    for (RegExpMatch match in column.allMatches(
      File(path).readAsStringSync(),
    )) {
      if (known.contains(match[1])) continue;
      throw SpecException(
        '$path has the column ${match[1]}, but the spec does not. Add it to '
        'the spec, or remove ${model.name} from the spec: a parent can be a '
        'model that the app has.',
      );
    }
  }

  /// A new model next to an old migration needs the columns there.
  void _checkOldMigration(ModelSpec model, List<String> kept) {
    String? path = _existingMigration('create_${model.table}_table');
    if (path == null || !kept.contains(path)) return;
    _checkWords(path, <String>[
      for (ParentSpec parent in model.belongsTo) parent.key,
      for (FieldSpec field in model.fields) field.name,
    ]);
  }

  /// New files next to an old model or DTO compile only when the old ones
  /// have the fields of the spec. The columns can come from many
  /// migrations, so the model decides. For a new parent there is a note.
  void _checkOldCode(
    ModelSpec model,
    List<String> kept,
    Set<ModelSpec> newModels,
  ) {
    List<ParentSpec> parents = <ParentSpec>[
      for (ParentSpec parent in model.belongsTo)
        if (!newModels.contains(parent.model)) parent,
    ];
    List<String> words = <String>[
      for (ParentSpec parent in parents) parent.keyVariable,
      for (FieldSpec field in model.fields) field.variable,
    ];
    _checkWords(_modelFile(model), <String>[
      ...words,
      for (ParentSpec parent in parents) parent.variable,
    ]);
    String dto = _dtoFile(model.name);
    if (kept.contains(dto)) _checkWords(dto, words);
  }

  void _checkWords(String path, List<String> words) {
    String text = File(path).readAsStringSync();
    for (String word in words) {
      if (_hasWord(text, word)) continue;
      throw SpecException(
        '$path is there, but it has no $word. Add it to that file, or '
        'remove it from the spec.',
      );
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
      String text = file.readAsStringSync();
      // the ORM uses the snake name for a model with no `table`
      models[name] = table.firstMatch(text)?.group(1) ?? name;
    }
    return models;
  }

  static bool _isNotEmpty(String text) => text.isNotEmpty;

  /// A `belongs_to` makes a number that points to `id`.
  void _checkKeys(FeatureSpec spec) {
    RegExp other = RegExp(
      r'''@DoxModel\([^)]*\b(primaryKey:\s*['"](?!id['"])|primaryKeyType:(?!\s*int\b))''',
    );
    for (ModelSpec model in spec.models) {
      for (String name in <String>[
        model.name,
        for (ParentSpec parent in model.belongsTo) parent.name,
      ]) {
        File file = File('lib/app/models/$name/$name.model.dart');
        if (!file.existsSync() || !other.hasMatch(file.readAsStringSync())) {
          continue;
        }
        throw SpecException(
          '${model.name}: the primary key of $name must be a number with the '
          'name id.',
        );
      }
    }
  }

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
