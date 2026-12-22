import 'package:dox_migration/dox_migration.dart';
import 'package:yaml/yaml.dart';

import '../utils/utils.dart';

/// A spec file that is not correct. [message] says where and how.
class SpecException implements Exception {
  const SpecException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The models of a `dox make:feature` spec file, parents first.
class FeatureSpec {
  const FeatureSpec(this.models);

  final List<ModelSpec> models;

  /// Reads the YAML [text]. [existing] gives the table of a model that the
  /// app has, by its snake name. An unknown key or rule is an error, so a
  /// typing error never gives half a feature.
  factory FeatureSpec.parse(
    String text, {
    Map<String, String> existing = const <String, String>{},
  }) {
    Object? doc;
    try {
      doc = loadYaml(text);
    } on YamlException catch (error) {
      throw SpecException('The spec is not valid YAML: ${error.message}');
    }
    Map<String, Object?> root = _map(doc, 'The spec');
    _onlyKeys(root, const <String>{'models'}, 'The spec');
    Map<String, Object?> items = _map(root['models'], '`models`');
    Map<String, ModelSpec> models = <String, ModelSpec>{};
    for (MapEntry<String, Object?> item in items.entries) {
      ModelSpec model = ModelSpec._parse(item.key, item.value);
      models[model.name] = model;
    }
    if (models.isEmpty) throw const SpecException('`models` is empty.');
    for (ModelSpec model in models.values) {
      model._link(models, existing);
    }
    return FeatureSpec(_sorted(models));
  }

  /// A table must be there before a foreign key can point to it.
  static List<ModelSpec> _sorted(Map<String, ModelSpec> models) {
    List<ModelSpec> done = <ModelSpec>[];
    List<ModelSpec> left = models.values.toList();
    while (left.isNotEmpty) {
      int before = left.length;
      for (ModelSpec model in left.toList()) {
        bool waits = false;
        for (ParentSpec parent in model.belongsTo) {
          if (left.contains(parent.model)) waits = true;
        }
        if (waits) continue;
        done.add(model);
        left.remove(model);
      }
      if (left.length == before) {
        throw SpecException(
          'These models belong to each other in a circle: '
          '${left.map(_nameOf).join(', ')}.',
        );
      }
    }
    return done;
  }

  static String _nameOf(ModelSpec model) => model.name;
}

/// One model of the spec.
class ModelSpec {
  ModelSpec._(this.name, this.fields, this.actions, this.auth);

  factory ModelSpec._parse(String key, Object? value) {
    String name = pascalToSnake(key);
    if (!_name.hasMatch(name)) {
      throw SpecException('"$key" is not a valid model name.');
    }
    Map<String, Object?> json = _map(value, name);
    _onlyKeys(json, const <String>{
      'fields',
      'belongs_to',
      'has_many',
      'routes',
      'auth',
    }, name);
    List<FieldSpec> fields = <FieldSpec>[
      for (MapEntry<String, Object?> field in _map(
        json['fields'],
        '$name.fields',
      ).entries)
        FieldSpec._parse(name, field.key, field.value),
    ];
    if (fields.isEmpty) throw SpecException('$name.fields is empty.');
    List<String> actions = json.containsKey('routes')
        ? _list(json['routes'], '$name.routes')
        : allActions;
    for (String action in actions) {
      if (!allActions.contains(action)) {
        throw SpecException(
          '$name.routes: "$action" is not a route. '
          'Use ${allActions.join(', ')}.',
        );
      }
    }
    Object auth = json['auth'] ?? false;
    if (auth is! bool) {
      throw SpecException('$name.auth must be true or false.');
    }
    ModelSpec model = ModelSpec._(name, fields, actions.toSet(), auth);
    model._parents = _list(json['belongs_to'], '$name.belongs_to');
    model._children = _list(json['has_many'], '$name.has_many');
    return model;
  }

  static const List<String> allActions = <String>[
    'index',
    'show',
    'store',
    'update',
    'destroy',
  ];

  /// `order_item`
  final String name;
  final List<FieldSpec> fields;
  final Set<String> actions;

  /// true: each route needs a user
  final bool auth;

  final List<ParentSpec> belongsTo = <ParentSpec>[];
  final List<ModelSpec> hasMany = <ModelSpec>[];
  List<String> _parents = const <String>[];
  List<String> _children = const <String>[];

  /// `OrderItem`
  String get className => snakeToPascal(name);

  /// `orderItem`
  String get variable => toPascalWithFirstLetterLowerCase(name);

  /// `order_items`
  String get table => ForeignIdColumnDefinition.guessTable(name);

  /// `orderItems`
  String get plural => toPascalWithFirstLetterLowerCase(table);

  /// `/api/order-items`
  String get path => '/api/${table.replaceAll('_', '-')}';

  bool get writes => actions.contains('store') || actions.contains('update');

  /// How the model `other` belongs to this one.
  ParentSpec parentOf(ModelSpec other) {
    for (ParentSpec parent in other.belongsTo) {
      if (parent.name == name) return parent;
    }
    throw StateError('$other does not belong to $name');
  }

  /// true when a parent, or a parent of it, is not in the spec
  bool get needsExisting {
    for (ParentSpec parent in belongsTo) {
      if (parent.isNullable) continue;
      if (parent.model?.needsExisting ?? true) return true;
    }
    return false;
  }

  void _link(Map<String, ModelSpec> models, Map<String, String> existing) {
    for (String text in _parents) {
      List<String> words = text.split('|');
      String parent = pascalToSnake(words.first.trim());
      Set<String> options = <String>{
        for (String word in words.skip(1)) word.trim(),
      };
      Set<String> unknown = options.difference(const <String>{
        'nullable',
        'cascade',
      });
      if (unknown.isNotEmpty) {
        throw SpecException(
          '$name.belongs_to: "${unknown.first}" is not an option. '
          'Use nullable or cascade.',
        );
      }
      if (parent == name) {
        throw SpecException('$name.belongs_to: $name can not have itself.');
      }
      String? table = models[parent]?.table ?? existing[parent];
      if (table == null) {
        throw SpecException(
          '$name.belongs_to: there is no model $parent in the spec or in '
          'lib/app/models.',
        );
      }
      belongsTo.add(
        ParentSpec(
          name: parent,
          table: table,
          model: models[parent],
          isNullable: options.contains('nullable'),
          cascades: options.contains('cascade'),
        ),
      );
    }
    for (String text in _children) {
      String child = pascalToSnake(text);
      ModelSpec? model = models[child];
      bool linked = false;
      for (String parent in model?._parents ?? const <String>[]) {
        if (pascalToSnake(parent.split('|').first.trim()) == name) {
          linked = true;
        }
      }
      if (model == null || !linked) {
        throw SpecException(
          '$name.has_many: add the model $child to the spec, with '
          '`belongs_to: [$name]`.',
        );
      }
      hasMany.add(model);
    }
    // two members with one name do not compile
    Set<String> names = <String>{};
    for (String member in <String>[
      for (FieldSpec field in fields) field.variable,
      for (ParentSpec parent in belongsTo) ...<String>[
        parent.variable,
        parent.keyVariable,
      ],
      for (ModelSpec child in hasMany) child.plural,
    ]) {
      if (!names.add(member)) {
        throw SpecException('$name has two members with the name $member.');
      }
    }
  }
}

/// The parent in a `belongs_to`.
class ParentSpec {
  const ParentSpec({
    required this.name,
    required this.table,
    required this.model,
    required this.isNullable,
    required this.cascades,
  });

  final String name;
  final String table;

  /// null for a model that the app already has
  final ModelSpec? model;
  final bool isNullable;

  /// a delete of the parent also deletes this model
  final bool cascades;

  String get className => snakeToPascal(name);
  String get variable => toPascalWithFirstLetterLowerCase(name);

  /// `customer_id`
  String get key => '${name}_id';
  String get keyVariable => toPascalWithFirstLetterLowerCase(key);

  /// true when the database refuses to delete a parent that has children
  bool get restricts => !isNullable && !cascades;
}

/// One field, like `string|email|unique`.
class FieldSpec {
  const FieldSpec._({
    required this.name,
    required this.type,
    required this.options,
    this.min,
    this.max,
    this.values = const <String>[],
    this.defaultValue,
  });

  factory FieldSpec._parse(String model, String name, Object? value) {
    String where = '$model.$name';
    if (!_name.hasMatch(name)) {
      throw SpecException('$where: write the name in snake_case.');
    }
    if (const <String>{'id', 'created_at', 'updated_at'}.contains(name)) {
      throw SpecException('$where: each model already has this field.');
    }
    if (_reserved.contains(toPascalWithFirstLetterLowerCase(name))) {
      throw SpecException('$where: Dart or the model already uses this name.');
    }
    if (value is! String) {
      throw SpecException('$where must be text, like `string|max:50`.');
    }
    List<String> words = <String>[
      for (String word in value.split('|')) word.trim(),
    ];
    String type = words.first;
    if (!types.containsKey(type)) {
      throw SpecException(
        '$where: "$type" is not a type. Use ${types.keys.join(', ')}.',
      );
    }
    bool isText = type == 'string' || type == 'text';
    bool isNumber = type == 'int' || type == 'bigint' || type == 'double';
    Set<String> options = <String>{};
    num? min;
    num? max;
    List<String> values = const <String>[];
    String? defaultValue;
    for (String word in words.skip(1)) {
      int colon = word.indexOf(':');
      String rule = colon < 0 ? word : word.substring(0, colon);
      String argument = colon < 0 ? '' : word.substring(colon + 1).trim();
      bool valid = colon < 0
          ? rule == 'nullable' ||
                rule == 'unique' ||
                rule == 'hidden' ||
                isText && _textRules.contains(rule)
          : argument.isNotEmpty &&
                (rule == 'default' ||
                    rule == 'in' && isText ||
                    (rule == 'min' || rule == 'max') && (isText || isNumber));
      if (!valid) {
        throw SpecException('$where: "$word" is not a rule for $type.');
      }
      switch (rule) {
        case 'min':
          min = _number(argument, where, whole: type != 'double');
        case 'max':
          max = _number(argument, where, whole: type != 'double');
        case 'in':
          values = <String>[for (String v in argument.split(',')) v.trim()];
        case 'default':
          defaultValue = argument;
        default:
          options.add(rule);
      }
    }
    FieldSpec field = FieldSpec._(
      name: name,
      type: type,
      options: options,
      min: min,
      max: max,
      values: values,
      defaultValue: defaultValue,
    );
    field._check(where);
    return field;
  }

  /// the type in the spec => the type in Dart
  static const Map<String, String> types = <String, String>{
    'string': 'String',
    'text': 'String',
    'int': 'int',
    'bigint': 'int',
    'double': 'double',
    'bool': 'bool',
    'datetime': 'DateTime',
  };

  static const Set<String> _textRules = <String>{
    'email',
    'url',
    'uuid',
    'trim',
  };

  /// `paid_at`
  final String name;
  final String type;

  /// the rules with no value, like `unique`
  final Set<String> options;
  final num? min;
  final num? max;

  /// from `in:draft,paid`
  final List<String> values;
  final String? defaultValue;

  String get variable => toPascalWithFirstLetterLowerCase(name);
  String get dartType => types[type]!;
  bool get isNullable => options.contains('nullable');
  bool get isUnique => options.contains('unique');
  bool get isHidden => options.contains('hidden');

  /// true when the client must send it
  bool get isRequired => !isNullable && defaultValue == null;

  void _check(String where) {
    num? low = min;
    num? high = max;
    if (low != null && high != null && low > high) {
      throw SpecException('$where: min is more than max.');
    }
    if (type == 'string' && high != null && (high < 1 || high > 255)) {
      throw SpecException('$where: max of a string is 1 to 255. Use text.');
    }
    if (isUnique && type == 'text') {
      throw SpecException('$where: a unique field must be a string, not text.');
    }
    String? value = defaultValue;
    if (value == null) return;
    if (isNullable) {
      throw SpecException('$where: use nullable or default, not the two.');
    }
    bool valid = switch (dartType) {
      'int' => int.tryParse(value) != null,
      'double' => double.tryParse(value)?.isFinite ?? false,
      'bool' => value == 'true' || value == 'false',
      'DateTime' => false,
      _ => values.isEmpty || values.contains(value),
    };
    if (!valid) {
      throw SpecException('$where: "$value" can not be the default.');
    }
  }

  static num _number(String text, String where, {required bool whole}) {
    num? value = whole ? int.tryParse(text) : num.tryParse(text);
    if (value == null || !value.isFinite) {
      throw SpecException('$where: "$text" is not a number.');
    }
    return value;
  }
}

final RegExp _name = RegExp(r'^[a-z][a-z0-9]*(_[a-z0-9]+)*$');

/// words of Dart, and members of a dox_orm model, that a field can not use
const Set<String> _reserved = <String>{
  'assert', 'await', 'break', 'case', 'catch', 'class', 'const', 'continue', //
  'default', 'do', 'else', 'enum', 'extends', 'false', 'final', 'finally',
  'for', 'if', 'in', 'is', 'new', 'null', 'rethrow', 'return', 'super',
  'switch', 'this', 'throw', 'true', 'try', 'var', 'void', 'while', 'with',
  'yield', 'all', 'connection', 'count', 'create', 'debug', 'delete',
  'distinct', 'fillable', 'find', 'get', 'hidden', 'join', 'limit', 'offset',
  'original', 'preload', 'query', 'save', 'schema', 'select', 'sum',
  'table', 'update', 'where',
};

Map<String, Object?> _map(Object? value, String where) {
  if (value is! Map) throw SpecException('$where must be a map.');
  return <String, Object?>{
    for (MapEntry<Object?, Object?> entry in value.entries)
      '${entry.key}': entry.value,
  };
}

List<String> _list(Object? value, String where) {
  if (value == null) return const <String>[];
  if (value is! List) throw SpecException('$where must be a list.');
  return <String>[for (Object? item in value) '$item'];
}

void _onlyKeys(Map<String, Object?> map, Set<String> keys, String where) {
  for (String key in map.keys) {
    if (keys.contains(key)) continue;
    throw SpecException(
      '$where has the unknown key "$key". Use ${keys.join(', ')}.',
    );
  }
}
