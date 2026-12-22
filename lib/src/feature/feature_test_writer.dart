import 'feature_spec.dart';
import 'feature_writer.dart';

/// Writes the HTTP test of one model of a spec. It uses the database of
/// the app and deletes the rows that it makes.
class FeatureTestWriter {
  const FeatureTestWriter(this.package);

  final String package;

  String write(ModelSpec model) {
    // no user, or a parent that this file can not make: no rows
    bool makesRows = !model.auth && !model.needsExisting;
    List<ModelSpec> parents = makesRows ? _parents(model) : <ModelSpec>[];
    bool usesModel = makesRows;
    bool usesStamp =
        makesRows && <ModelSpec>[...parents, model].any(_hasUnique);
    List<String> imports = <String>[
      "import 'package:dox_core/testing.dart';",
      "import 'package:dox_migration/dox_migration.dart';",
      "import 'package:$package/config/app.dart';",
      "import 'package:$package/config/database.dart';",
      "import 'package:test/test.dart';",
      if (usesModel)
        for (ModelSpec used in <ModelSpec>[...parents, model])
          "import 'package:$package/app/models/${used.name}/"
              "${used.name}.model.dart';",
    ]..sort();
    return '''
${imports.join('\n')}

import '../db/migration/migrations.dart';

void main() {
  late DoxTestClient client;
${usesStamp ? '  String stamp = DateTime.now().microsecondsSinceEpoch.toRadixString(36);\n' : ''}${_parentLines(parents, '  late {type} {name};\n')}
  setUpAll(() async {
    client = await DoxTestClient.start(appConfig);
    await Migrator(
      migrations: migrations,
      config: databaseConfig.getConnectionConfig(),
    ).migrate();
${parents.map(_makeParent).join()}  });

  tearDownAll(() async {
${_parentLines(parents.reversed, '    await {name}.delete();\n')}    await client.close();
  });

${model.auth ? _authTest(model) : _tests(model, makesRows)}}
''';
  }

  /// the parents of [model] and their parents, the oldest first
  List<ModelSpec> _parents(ModelSpec model) {
    List<ModelSpec> all = <ModelSpec>[];
    for (ParentSpec parent in model.belongsTo) {
      ModelSpec? spec = parent.model;
      if (parent.isNullable || spec == null) continue;
      for (ModelSpec item in <ModelSpec>[..._parents(spec), spec]) {
        if (!all.contains(item)) all.add(item);
      }
    }
    return all;
  }

  static bool _hasUnique(ModelSpec model) {
    for (FieldSpec field in model.fields) {
      if (field.isUnique && field.isRequired && field.dartType == 'String') {
        return true;
      }
    }
    return false;
  }

  String _parentLines(Iterable<ModelSpec> parents, String line) {
    return <String>[
      for (ModelSpec parent in parents)
        line
            .replaceAll('{type}', parent.className)
            .replaceAll('{name}', parent.variable),
    ].join();
  }

  String _makeParent(ModelSpec parent) {
    StringBuffer code = StringBuffer(
      '    ${parent.variable} = ${parent.className}()',
    );
    for (ParentSpec above in parent.belongsTo) {
      if (above.isNullable) continue;
      code.write('..${above.keyVariable} = ${above.variable}.id');
    }
    for (FieldSpec field in parent.fields) {
      if (field.isNullable) continue;
      code.write('..${field.variable} = ${_sample(field, json: false)}');
    }
    code.writeln(';\n    await ${parent.variable}.save();');
    return '$code';
  }

  String _authTest(ModelSpec model) {
    StringBuffer calls = StringBuffer();
    for (MapEntry<String, String> route in _calls(model).entries) {
      if (!model.actions.contains(route.key)) continue;
      calls.writeln('    (await client.${route.value}).expectStatus(401);');
    }
    return '''
  test('${model.path}: a client with no user gets 401', () async {
$calls  });
''';
  }

  Map<String, String> _calls(ModelSpec model) {
    String path = model.path;
    return <String, String>{
      'index': "get('$path')",
      'show': "get('$path/1')",
      'store': "post('$path', body: <String, Object?>{})",
      'update': "put('$path/1', body: <String, Object?>{})",
      'destroy': "delete('$path/1')",
    };
  }

  String _tests(ModelSpec model, bool makesRows) {
    Set<String> actions = model.actions;
    String path = model.path;
    StringBuffer tests = StringBuffer();
    if (makesRows) {
      bool stores = actions.contains('store');
      tests.writeln("  test('$path: ${_title(actions)}', () async {");
      if (model.writes) {
        tests.writeln('    Map<String, Object?> body = <String, Object?>{');
        for (ParentSpec parent in model.belongsTo) {
          if (parent.isNullable) continue;
          tests.writeln("      '${parent.key}': ${parent.variable}.id,");
        }
        for (FieldSpec field in model.fields) {
          if (!field.isRequired) continue;
          tests.writeln(
            "      '${field.name}': ${_sample(field, json: true)},",
          );
        }
        tests.writeln('    };');
      }
      if (stores) {
        tests.writeln('''
    TestResponse made = await client.post('$path', body: body);
    made.expectStatus(201);
    Object? id = (made.json as Map<String, dynamic>)['id'];''');
      } else {
        tests.writeln(
          _makeParent(model).replaceFirst(
            '    ${model.variable} =',
            '    ${model.className} ${model.variable} =',
          ),
        );
        tests.writeln('    Object? id = ${model.variable}.id;');
      }
      if (actions.contains('index')) {
        tests.writeln("    (await client.get('$path')).expectStatus(200);");
      }
      if (actions.contains('show')) {
        tests.writeln(
          "    (await client.get('$path/\$id')).expectStatus(200);",
        );
      }
      if (actions.contains('update')) {
        tests.writeln(
          "    (await client.put('$path/\$id', body: body)).expectStatus(200);",
        );
      }
      if (actions.contains('destroy')) {
        tests.writeln(
          "    (await client.delete('$path/\$id')).expectStatus(200);",
        );
        tests.writeln(
          '    expect(await ${model.className}().find(id), isNull);',
        );
      } else {
        tests.writeln(
          "    await ${model.className}().where('id', id).delete();",
        );
      }
      tests.writeln('  });\n');
    } else if (actions.contains('index')) {
      tests.writeln('''
  test('$path: list', () async {
    (await client.get('$path')).expectStatus(200);
  });
''');
    }
    bool hasRequired = false;
    for (ParentSpec parent in model.belongsTo) {
      if (!parent.isNullable) hasRequired = true;
    }
    for (FieldSpec field in model.fields) {
      if (field.isRequired) hasRequired = true;
    }
    if (actions.contains('store') && hasRequired) {
      tests.writeln('''
  test('$path: a body with no fields gets 422', () async {
    TestResponse res = await client.post('$path', body: <String, Object?>{});
    res.expectStatus(422);
  });
''');
    }
    if (tests.isEmpty) {
      tests.writeln('''
  test('$path: the app starts', () async {
    expect(client.baseUri.port, isPositive);
  });
''');
    }
    return '$tests';
  }

  String _title(Set<String> actions) {
    return <String>[
      for (String action in ModelSpec.allActions)
        if (actions.contains(action)) action,
    ].join(', ');
  }

  /// A value that passes the rules of [field], as Dart code.
  String _sample(FieldSpec field, {required bool json}) {
    switch (field.dartType) {
      case 'bool':
        return 'true';
      case 'DateTime':
        return json ? "'2026-01-01T00:00:00Z'" : 'DateTime.utc(2026)';
      case 'int' || 'double':
        num value = 1;
        num? min = field.min;
        num? max = field.max;
        if (min != null && value < min) value = min;
        if (max != null && value > max) value = max;
        if (field.isUnique) {
          return field.dartType == 'int'
              ? 'DateTime.now().millisecondsSinceEpoch % 1000000 + $value'
              : 'DateTime.now().millisecondsSinceEpoch % 1000000 + '
                    '${value.toDouble()}';
        }
        return field.dartType == 'int' ? '$value' : '${value.toDouble()}';
    }
    if (field.values.isNotEmpty) return FeatureWriter.quote(field.values.first);
    String end = field.isUnique ? r'$stamp' : '';
    if (field.options.contains('email')) return "'a$end@example.com'";
    if (field.options.contains('url')) return "'https://example.com/$end'";
    if (field.options.contains('uuid')) {
      return "'00000000-0000-4000-8000-000000000001'";
    }
    // the stamp has 11 characters
    int length = field.isUnique ? 11 : 0;
    int min = (field.min ?? 1).toInt();
    int fill = min > length + 1 ? min - length : 1;
    int? max = field.max?.toInt();
    if (max != null && length + fill > max) {
      fill = max > length ? max - length : 0;
    }
    return "'${'a' * fill}$end'";
  }
}
