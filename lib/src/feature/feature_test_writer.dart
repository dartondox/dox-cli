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
    String makers = parents.map(_makeParent).join();
    String tests = model.auth ? _authTest(model) : _tests(model, makesRows);
    bool usesStamp = RegExp(r'\$stamp\b|\bstamp\.').hasMatch('$makers$tests');
    List<String> imports = <String>[
      "import 'package:dox_core/testing.dart';",
      "import 'package:dox_migration/dox_migration.dart';",
      "import 'package:$package/config/app.dart';",
      "import 'package:$package/config/database.dart';",
      "import 'package:test/test.dart';",
      if (makesRows)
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
$makers  });

  tearDownAll(() async {
${_parentLines(parents.reversed, '    await {name}.forceDelete();\n')}    await client.close();
  });

$tests}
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

  /// The variable of a parent. The prefix keeps it away from the other
  /// names of the test, like `client`.
  static String _variable(ModelSpec parent) => 'parent${parent.className}';

  String _parentLines(Iterable<ModelSpec> parents, String line) {
    return <String>[
      for (ModelSpec parent in parents)
        line
            .replaceAll('{type}', parent.className)
            .replaceAll('{name}', _variable(parent)),
    ].join();
  }

  String _makeParent(ModelSpec parent) {
    StringBuffer code = StringBuffer(
      '    ${_variable(parent)} = ${parent.className}()',
    );
    for (ParentSpec above in parent.belongsTo) {
      if (above.isNullable) continue;
      code.write('..${above.keyVariable} = ${_variable(above.model!)}.id');
    }
    for (FieldSpec field in parent.fields) {
      if (field.isNullable) continue;
      code.write('..${field.variable} = ${_sample(field, json: false)}');
    }
    code.writeln(';\n    await ${_variable(parent)}.save();');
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
          tests.writeln(
            "      '${parent.key}': ${_variable(parent.model!)}.id,",
          );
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
            '    ${_variable(model)} =',
            '    ${model.className} ${_variable(model)} =',
          ),
        );
        tests.writeln('    Object? id = ${_variable(model)}.id;');
      }
      if (actions.contains('index')) {
        tests.writeln("    (await client.get('$path')).expectStatus(200);");
      }
      if (actions.contains('show')) {
        tests.writeln(
          "    (await client.get('$path/\$id')).expectStatus(200);",
        );
      }
      if (actions.contains('update')) _writeUpdate(tests, model);
      if (actions.contains('destroy')) {
        tests.writeln(
          "    (await client.delete('$path/\$id')).expectStatus(200);",
        );
        tests.writeln(
          '    expect(await ${model.className}().find(id), isNull);',
        );
      } else {
        tests.writeln(
          "    await ${model.className}().where('id', id).forceDelete();",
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

  /// Changes one field, so the test fails when the update saves nothing.
  void _writeUpdate(StringBuffer tests, ModelSpec model) {
    for (FieldSpec field in model.fields) {
      String? value = _other(field);
      if (value == null) continue;
      // the row has the default, which must also change
      if (field.defaultValue != null && _isDefault(field, value)) {
        value = _sample(field, json: true);
        if (_isDefault(field, value)) continue;
      }
      tests.writeln('''
    TestResponse changed = await client.put(
      '${model.path}/\$id',
      body: <String, Object?>{...body, '${field.name}': $value},
    );
    changed.expectStatus(200);
    ${model.className}? saved = await ${model.className}().find(id);
    expect(saved?.${field.variable}, $value);''');
      return;
    }
    tests.writeln(
      "    (await client.put('${model.path}/\$id', body: body))"
      '.expectStatus(200);',
    );
  }

  static bool _isDefault(FieldSpec field, String value) {
    String old = field.defaultValue!;
    num? number = num.tryParse(old);
    return value == old ||
        value == FeatureWriter.quote(old) ||
        number != null && num.tryParse(value) == number;
  }

  /// A value that is not the one of [_sample], or null when that is not
  /// easy to say.
  String? _other(FieldSpec field) {
    if (field.isUnique) return null;
    if (field.values.isNotEmpty) {
      return field.values.length < 2
          ? null
          : FeatureWriter.quote(field.values.last);
    }
    for (String rule in const <String>['email', 'url', 'uuid']) {
      if (field.options.contains(rule)) return null;
    }
    switch (field.dartType) {
      case 'String':
        return _text(field).replaceAll('a', 'b');
      case 'bool':
        return 'false';
      case 'int' || 'double':
        num value = num.parse(_number(field)) + 1;
        return value > (field.max ?? value) ? null : '$value';
    }
    return null;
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
        if (!field.isUnique) {
          return json ? "'2026-01-01T00:00:00Z'" : 'DateTime.utc(2026)';
        }
        // MySQL keeps only full seconds
        return 'DateTime.utc(2000).add(Duration(seconds: '
            'DateTime.now().microsecondsSinceEpoch % 2000000000))'
            '${json ? '.toIso8601String()' : ''}';
      case 'int' || 'double':
        return _number(field);
    }
    if (field.values.isNotEmpty) return FeatureWriter.quote(field.values.first);
    if (field.options.contains('uuid')) {
      if (!field.isUnique) return "'00000000-0000-4000-8000-000000000001'";
      return "'00000000-0000-4000-8000-\${(DateTime.now()"
          ".microsecondsSinceEpoch % 0xffffffffffff).toRadixString(16)"
          ".padLeft(12, '0')}'";
    }
    if (field.options.contains('email')) return _text(field, end: '@a.io');
    if (field.options.contains('url')) {
      return _text(field, start: 'https://a.io/');
    }
    return _text(field);
  }

  String _number(FieldSpec field) {
    num low = field.min ?? 1;
    num high = field.max ?? (low + 1000000);
    if (field.min == null && low > high) low = high;
    if (field.type == 'int' && high > FieldSpec.maxInt) high = FieldSpec.maxInt;
    String value = field.dartType == 'int' ? '$low' : '${low.toDouble()}';
    int size = (high - low).floor() + 1;
    if (!field.isUnique || size < 2) return value;
    return 'DateTime.now().microsecondsSinceEpoch % $size + $value';
  }

  /// the length of `stamp` in the test, up to the year 2085
  static const int _stampLength = 10;

  /// [start], some letters and [end], with a length that the field allows.
  /// A unique field gets the last letters of the stamp, which change most.
  String _text(FieldSpec field, {String start = '', String end = ''}) {
    int fixed = start.length + end.length;
    int rest = (field.max ?? 255).toInt() - fixed;
    int stamp = 0;
    if (field.isUnique) stamp = rest < _stampLength ? rest : _stampLength;
    int fill = (field.min ?? 1).toInt() - fixed - stamp;
    if (fill < 1) fill = stamp < rest ? 1 : 0;
    String unique = switch (stamp) {
      0 => '',
      _stampLength => r'$stamp',
      _ => '\${stamp.substring(${_stampLength - stamp})}',
    };
    if (fixed + fill == 0 && stamp < _stampLength) {
      return 'stamp.substring(${_stampLength - stamp})';
    }
    return "'$start${'a' * fill}$unique$end'";
  }
}
