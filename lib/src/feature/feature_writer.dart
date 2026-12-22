import 'feature_spec.dart';
import 'feature_test_writer.dart';

/// Writes the Dart code of one model of a spec. The same spec always gives
/// the same code.
class FeatureWriter {
  const FeatureWriter(this.package);

  static const String authImport = "import 'package:dox_auth/dox_auth.dart';";

  /// the member of a router that lets only users in
  static const String authGetter =
      '  @override\n'
      '  List<dynamic> get middleware => <dynamic>[AuthMiddleware()];';

  /// the name of the app package
  final String package;

  /// path => code, for every file of [model] but the migration
  Map<String, String> files(ModelSpec model) {
    String name = model.name;
    return <String, String>{
      'lib/app/models/$name/$name.model.dart': _model(model),
      if (model.writes)
        'lib/app/dtos/save_$name/save_$name.dto.dart': _dto(model),
      if (model.actions.isNotEmpty) ...<String, String>{
        'lib/app/http/controllers/$name.controller.dart': _controller(model),
        'lib/routes/$name.dart': _router(model),
        'test/${name}_test.dart': FeatureTestWriter(package).write(model),
      },
    };
  }

  /// `'text'` as Dart code
  static String quote(String text) {
    String safe = text
        .replaceAll(r'\', r'\\')
        .replaceAll("'", r"\'")
        .replaceAll(r'$', r'\$')
        .replaceAll('\n', r'\n')
        .replaceAll('\r', r'\r');
    return "'$safe'";
  }

  String migration(ModelSpec model) {
    StringBuffer columns = StringBuffer();
    for (ParentSpec parent in model.belongsTo) {
      columns.writeln(keyColumn(parent));
    }
    for (FieldSpec field in model.fields) {
      columns.write("table.${_columnMethod(field)}('${field.name}'");
      if (field.type == 'string' && field.max != null) {
        columns.write(', ${field.max}');
      }
      columns.write(')');
      if (field.isNullable) columns.write('.nullable()');
      if (field.isUnique) columns.write('.unique()');
      columns.writeln(';');
    }
    return '''
// ignore_for_file: file_names
import 'package:dox_migration/dox_migration.dart';

class Create${_pascalTable(model)}Table extends Migration {
  @override
  Future<void> up(Schema schema) async {
    await schema.create('${model.table}', (Table table) {
      table.id();
$columns      table.timestamps();
    });
  }

  @override
  Future<void> down(Schema schema) async {
    await schema.dropIfExists('${model.table}');
  }
}
''';
  }

  String _pascalTable(ModelSpec model) {
    return '${model.plural[0].toUpperCase()}${model.plural.substring(1)}';
  }

  String _columnMethod(FieldSpec field) {
    return switch (field.type) {
      'int' => 'integer',
      'bigint' => 'bigInteger',
      'bool' => 'boolean',
      'datetime' => 'dateTime',
      // TEXT of MySQL has 65535 bytes, a letter has at most 4
      'text' when (field.max ?? 65535) > 16383 => 'longText',
      _ => field.type,
    };
  }

  String modelImport(String name) {
    return "import 'package:$package/app/models/$name/$name.model.dart';";
  }

  String _imports(Iterable<String> lines) {
    return (lines.toSet().toList()..sort()).join('\n');
  }

  String _strings(Iterable<String> names) {
    return '<String>[${names.map(quote).join(', ')}]';
  }

  String _model(ModelSpec model) {
    String imports = _imports(<String>[
      "import 'package:dox_orm/dox_orm.dart';",
      for (ParentSpec parent in model.belongsTo) modelImport(parent.name),
      for (ModelSpec child in model.hasMany) modelImport(child.name),
    ]);
    StringBuffer members = StringBuffer();
    for (ParentSpec parent in model.belongsTo) {
      members.writeln('\n${key(parent)}');
    }
    for (FieldSpec field in model.fields) {
      members.writeln('\n@Column()\n${field.dartType}? ${field.variable};');
    }
    for (ParentSpec parent in model.belongsTo) {
      members.writeln('\n${parentRelation(parent)}');
    }
    for (ModelSpec child in model.hasMany) {
      members.writeln('\n${relation(model, child)}');
    }
    return '''
$imports

part '${model.name}.model.g.dart';

@DoxModel(table: '${model.table}')
class ${model.className} extends ${model.className}Generator {
  @override
  List<String> get hidden => ${_strings(<String>[for (FieldSpec field in model.fields)
      if (field.isHidden) field.name])};

  @override
  List<String> get fillable => ${_strings(<String>[for (ParentSpec parent in model.belongsTo) parent.key, for (FieldSpec field in model.fields) field.name])};
$members}
''';
  }

  /// The member of a model with the id of [parent].
  String key(ParentSpec parent) => '@Column()\nint? ${parent.keyVariable};';

  /// The `@BelongsTo` member of a model for [parent].
  String parentRelation(ParentSpec parent) {
    return "@BelongsTo(${parent.className}, foreignKey: '${parent.key}', "
        "localKey: 'id')\n${parent.className}? ${parent.variable};";
  }

  /// The column of [parent] in a migration.
  String keyColumn(ParentSpec parent) {
    StringBuffer code = StringBuffer("table.foreignId('${parent.key}')");
    if (parent.isNullable) code.write('.nullable()');
    code.write(".constrained('${parent.table}')");
    if (parent.cascades) {
      code.write('.cascadeOnDelete()');
    } else if (parent.isNullable) {
      code.write('.nullOnDelete()');
    }
    return '$code;';
  }

  /// The `@HasMany` member of [model] for [child].
  String relation(ModelSpec model, ModelSpec child) {
    return "@HasMany(${child.className}, foreignKey: '${model.name}_id', "
        "localKey: 'id')\n"
        'List<${child.className}> ${child.plural} = <${child.className}>[];';
  }

  String _dto(ModelSpec model) {
    String className = 'Save${model.className}';
    bool usesDatabase =
        model.belongsTo.isNotEmpty || model.fields.any(_isUnique);
    StringBuffer fields = StringBuffer();
    List<String> parameters = <String>[];
    for (ParentSpec parent in model.belongsTo) {
      String type = parent.isNullable ? 'int?' : 'int';
      fields.writeln(
        "@Exists('${parent.table}')\nfinal $type ${parent.keyVariable};\n",
      );
      parameters.add(
        '${parent.isNullable ? '' : 'required '}this.${parent.keyVariable}',
      );
    }
    for (FieldSpec field in model.fields) {
      _rules(model, field).forEach(fields.writeln);
      // a hidden field with no value keeps the old one, see `_fill`
      bool canMiss = field.isNullable || field.isHidden && !field.isRequired;
      fields.writeln(
        'final ${field.dartType}${canMiss ? '?' : ''} '
        '${field.variable};\n',
      );
      String? value = field.defaultValue;
      parameters.add(
        value != null && !field.isHidden
            ? 'this.${field.variable} = ${_literal(field, value)}'
            : '${field.isRequired ? 'required ' : ''}this.${field.variable}',
      );
    }
    return '''
import 'package:dox_core/dox_core.dart';
${usesDatabase ? "import 'package:dox_orm/dox_orm.dart' hide Schema;\n" : ''}
part 'save_${model.name}.dto.g.dart';

/// The input to create or change one ${_words(model.name)}.
@Dto()
class $className {
$fields  const $className({${parameters.join(', ')}});

  static const DtoSchema<$className> schema = \$${className}Dto;
}
''';
  }

  static bool _isUnique(FieldSpec field) => field.isUnique;

  String _literal(FieldSpec field, String value) {
    return switch (field.dartType) {
      'String' => quote(value),
      'int' => '${int.parse(value)}',
      'double' => '${double.parse(value)}',
      _ => value,
    };
  }

  List<String> _rules(ModelSpec model, FieldSpec field) {
    bool isText = field.dartType == 'String';
    // without a limit, a long text or a large number is an error of the
    // database (a 500)
    bool isInt = field.type == 'int';
    num? min = field.min ?? (isInt ? FieldSpec.minInt : null);
    num? max =
        field.max ??
        (isInt
            ? FieldSpec.maxInt
            : field.type == 'string' && field.values.isEmpty
            ? 255
            : null);
    return <String>[
      if (field.options.contains('trim')) '@Trim()',
      if (field.options.contains('email')) '@Email()',
      if (field.options.contains('url')) '@Url()',
      if (field.options.contains('uuid')) '@Uuid()',
      if (field.values.isNotEmpty)
        '@In(<Object>[${field.values.map(quote).join(', ')}])',
      if (min != null) '@${isText ? 'MinLength' : 'Min'}($min)',
      if (max != null) '@${isText ? 'MaxLength' : 'Max'}($max)',
      if (field.isUnique) "@Unique('${model.table}', ignoreParam: 'id')",
    ];
  }

  String _controller(ModelSpec model) {
    String type = model.className;
    String variable = model.variable;
    List<ModelSpec> used = <ModelSpec>[];
    String checks = _childChecks(
      model.name,
      model.children,
      '$variable.id',
      used,
    );
    bool destroys = model.actions.contains('destroy');
    // open routes do not show the rows of a model that needs a user
    String parents = <String>[
      for (ParentSpec parent in model.belongsTo)
        if (model.auth || !(parent.model?.auth ?? false)) parent.variable,
    ].map(_preload).join();
    String children = <String>[
      for (ModelSpec child in model.hasMany)
        if (model.auth || !child.auth) child.plural,
    ].map(_preload).join();
    String preloads = '$parents$children';
    String imports = _imports(<String>[
      "import 'package:dox_core/dox_core.dart';",
      if (model.actions.contains('index'))
        "import 'package:dox_orm/dox_orm.dart' hide Schema;",
      modelImport(model.name),
      if (destroys)
        for (ModelSpec child in used) modelImport(child.name),
      if (model.writes)
        "import 'package:$package/app/dtos/save_${model.name}/"
            "save_${model.name}.dto.dart';",
    ]);
    List<String> methods = <String>[
      if (model.actions.contains('index'))
        '''
  /// List ${_words(model.table)}, newest first
  Future<Pagination<$type>> index(DoxRequest req) async {
    return await $type()$parents.orderBy('id', 'desc').paginate(
      currentPage: req.integer('page', 1), perPage: 20);
  }''',
      if (model.actions.contains('show'))
        preloads.isEmpty
            ? '''
  /// Get one ${_words(model.name)}
  Future<$type> show($type $variable) async {
    return $variable;
  }'''
            : '''
  /// Get one ${_words(model.name)}
  Future<$type> show(int id) async {
    $type? $variable = await $type()$preloads.find(id);
    if ($variable == null) throw NotFoundHttpException();
    return $variable;
  }''',
      if (model.actions.contains('store'))
        '''
  /// Create one ${_words(model.name)}
  @Response(201, $type)
  Future<DoxResponse> store(Save$type body) async {
    $type $variable = $type();
    _fill($variable, body);
    await $variable.save();
    return response($variable).statusCode(201);
  }''',
      if (model.actions.contains('update'))
        '''
  /// Change one ${_words(model.name)}
  Future<$type> update($type $variable, Save$type body) async {
    _fill($variable, body);
    await $variable.save();
    return $variable;
  }''',
      if (destroys)
        '''
  /// Delete one ${_words(model.name)}
  Future<Map<String, String>> destroy($type $variable) async {
$checks    await $variable.delete();
    return <String, String>{'message': 'deleted'};
  }''',
      if (model.writes)
        '''
  void _fill($type $variable, Save$type body) {
${_fills(model)}  }''',
    ];
    return '''
$imports

@Inject()
class ${type}Controller {
${methods.join('\n\n')}
}
''';
  }

  /// The lines that copy the input to the model. A client can not see a
  /// hidden field, so an update without it does not remove its value.
  String _fills(ModelSpec model) {
    String variable = model.variable;
    StringBuffer code = StringBuffer();
    for (ParentSpec parent in model.belongsTo) {
      code.writeln(
        '    $variable.${parent.keyVariable} = body.${parent.keyVariable};',
      );
    }
    for (FieldSpec field in model.fields) {
      String name = field.variable;
      code.write('    $variable.$name = body.$name');
      if (field.isHidden && !field.isRequired) {
        code.write(' ?? $variable.$name');
        String? value = field.defaultValue;
        if (value != null) code.write(' ?? ${_literal(field, value)}');
      }
      code.writeln(';');
    }
    return '$code';
  }

  /// The checks of a delete that need a model of [created], and their
  /// imports, for a controller that is there. Empty when there are none.
  /// [children] belong to the model of [variable] and [name].
  String newDeleteChecks(
    String name,
    String variable,
    Iterable<ModelSpec> children,
    Set<ModelSpec> created,
  ) {
    List<ModelSpec> used = <ModelSpec>[];
    String checks = _childChecks(name, children, '$variable.id', used);
    if (!used.any(created.contains)) return '';
    String imports = _imports(<String>[
      for (ModelSpec child in used) modelImport(child.name),
    ]);
    return '$imports\n$checks';
  }

  /// Code that answers 409 when the database would refuse the delete: a
  /// child is there, or a child that the delete also removes has one. [ids]
  /// is the id, or a query of ids. The models go in [used].
  String _childChecks(
    String name,
    Iterable<ModelSpec> children,
    String ids,
    List<ModelSpec> used,
  ) {
    StringBuffer code = StringBuffer();
    bool isQuery = ids.contains('(');
    for (ModelSpec child in children) {
      ParentSpec parent = child.parentNamed(name);
      String rows =
          "${child.className}().${isQuery ? 'whereIn' : 'where'}"
          "('${parent.key}', $ids)";
      if (parent.restricts) {
        code.write('''
    if (await $rows.count() > 0) {
      throw HttpStatusException(409, message: 'Delete the ${_words(child.table)} first');
    }
''');
        if (!used.contains(child)) used.add(child);
      } else if (parent.cascades) {
        String deeper = _childChecks(
          child.name,
          child.children,
          "$rows.select('id')",
          used,
        );
        if (deeper.isNotEmpty && !used.contains(child)) used.add(child);
        code.write(deeper);
      }
    }
    return '$code';
  }

  static String _preload(String relation) => ".preload('$relation')";

  static String _words(String name) => name.replaceAll('_', ' ');

  String _router(ModelSpec model) {
    String controller = '${model.className}Controller';
    StringBuffer routes = StringBuffer();
    for (MapEntry<String, String> route in const <String, String>{
      'index': "get('/'",
      'show': "get('/{id}'",
      'store': "post('/'",
      'update': "put('/{id}'",
      'destroy': "delete('/{id}'",
    }.entries) {
      if (!model.actions.contains(route.key)) continue;
      routes.writeln(
        '    Route.${route.value}, ($controller c) => c.${route.key});',
      );
    }
    String imports = _imports(<String>[
      "import 'package:dox_core/dox_core.dart';",
      if (model.auth) authImport,
      "import 'package:$package/app/http/controllers/"
          "${model.name}.controller.dart';",
    ]);
    return '''
$imports

class ${model.className}Router extends Router {
  @override
  String get prefix => '${model.path.substring(1)}';
${model.auth ? '\n$authGetter\n' : ''}
  @override
  void register() {
$routes  }
}
''';
  }
}
