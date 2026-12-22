import 'package:dox_migration/dox_migration.dart';
import 'package:yaml/yaml.dart';

import '../utils/utils.dart';
import 'reserved_names.dart';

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
      if (models.containsKey(model.name)) {
        throw SpecException('The spec has the model ${model.name} two times.');
      }
      models[model.name] = model;
    }
    if (models.isEmpty) throw const SpecException('`models` is empty.');
    for (ModelSpec model in models.values) {
      model.table = existing[model.name] ?? model.table;
    }
    for (ModelSpec model in models.values) {
      model._link(models, existing);
    }
    List<ModelSpec> sorted = _sorted(models);
    for (ModelSpec model in sorted) {
      for (ParentSpec parent in model.belongsTo) {
        parent.model?.children.add(model);
      }
    }
    return FeatureSpec(sorted);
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
      throw SpecException(
        '"$key" is not a valid model name. Use letters, and a digit only '
        'after a letter, like Order or Line2.',
      );
    }
    // names in the controller, and words that an async method can not use
    if (ReservedNames.isType(snakeToPascal(name)) ||
        ReservedNames.isWord(toPascalWithFirstLetterLowerCase(name)) ||
        const <String>{'req', 'body', 'id', 'await', 'yield'}.contains(name)) {
      throw SpecException(
        '$name: Dart or Dox already uses this name. Use another name, like '
        'shop_$name.',
      );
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
    if (json.containsKey('routes') && json['routes'] == null) {
      throw SpecException('$name.routes is empty. For no routes, write [].');
    }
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

  /// each model that belongs to this one, also with no `has_many`
  final List<ModelSpec> children = <ModelSpec>[];
  List<String> _parents = const <String>[];
  List<String> _children = const <String>[];

  /// `OrderItem`
  String get className => snakeToPascal(name);

  /// `orderItem`
  String get variable => toPascalWithFirstLetterLowerCase(name);

  /// `order_items`, or the table of the model that the app has
  late String table = ForeignIdColumnDefinition.guessTable(name);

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
    throw StateError('${other.name} does not belong to $name');
  }

  /// true when a test can not make a row: a parent, or a parent of it, is
  /// not in the spec, or a unique field has so few values that two tests
  /// can take the same one
  bool get needsExisting {
    if (fields.any(_isScarce)) return true;
    for (ParentSpec parent in belongsTo) {
      if (parent.isNullable) continue;
      if (parent.model?.needsExisting ?? true) return true;
    }
    return false;
  }

  static bool _isScarce(FieldSpec field) => field.isScarce;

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
    // MySQL and Postgres have a limit for the name of a key
    for (String key in <String>[
      for (ParentSpec parent in belongsTo) '${table}_${parent.key}_foreign',
      for (FieldSpec field in fields)
        if (field.isUnique) '${table}_${field.name}_unique',
    ]) {
      if (key.length > 63) {
        throw SpecException(
          '$name: the database key $key has more than 63 letters. Use a '
          'shorter name.',
        );
      }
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
      // dox_builder writes a `get` method for each relation
      for (ParentSpec parent in belongsTo) 'get${parent.className}',
      for (ModelSpec child in hasMany) 'get${snakeToPascal(child.table)}',
    ]) {
      if (ReservedNames.isMember(member)) {
        throw SpecException(
          '$name: a model already has $member, so a field or a relation can '
          'not have this name.',
        );
      }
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
      throw SpecException(
        '$where: write the name in snake_case, with a digit only after a '
        'letter, like address1.',
      );
    }
    if (const <String>{'id', 'created_at', 'updated_at'}.contains(name)) {
      throw SpecException('$where: each model already has this field.');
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

  /// true for a unique field with less than 10000 values
  bool get isScarce {
    if (!isUnique) return false;
    if (dartType == 'String') return (max ?? 255) < 3;
    num? low = min;
    num? high = max;
    return low != null && high != null && high - low < 10000;
  }

  /// true when the client must send it
  bool get isRequired => !isNullable && defaultValue == null;

  /// The rules that make the form of a text.
  int get _formats {
    int count = values.isEmpty ? 0 : 1;
    for (String rule in const <String>['email', 'url', 'uuid']) {
      if (options.contains(rule)) count++;
    }
    return count;
  }

  /// Stops rules that no value can pass, and a default that the rules
  /// refuse. The DTO does not check a default.
  void _check(String where) {
    bool isText = dartType == 'String';
    num? low = min;
    num? high = max;
    if (isText && (low != null && low < 0 || high != null && high < 1)) {
      throw SpecException('$where: a length must be more than 0.');
    }
    if (type == 'string') {
      if (high != null && high > 255) {
        throw SpecException('$where: max of a string is 255. Use text.');
      }
      high ??= 255;
    }
    if (type == 'int') {
      for (num? limit in <num?>[low, high]) {
        if (limit != null && (limit < minInt || limit > maxInt)) {
          throw SpecException('$where: $limit is too large. Use bigint.');
        }
      }
    }
    if (low != null && high != null && low > high) {
      throw SpecException('$where: min $low is more than max $high.');
    }
    if (_formats > 1) {
      throw SpecException('$where: use only one of email, url, uuid and in.');
    }
    if (values.isNotEmpty) {
      if (min != null || max != null) {
        throw SpecException('$where: `in` can not have min or max.');
      }
      for (String value in values) {
        if (value.isEmpty || value.length > 255) {
          throw SpecException('$where: a value of `in` has 1 to 255 letters.');
        }
      }
    }
    int shortest = options.contains('uuid')
        ? 36
        : options.contains('url')
        ? 24
        : options.contains('email')
        ? 16
        : 0;
    if (isText && high != null && high < shortest) {
      throw SpecException('$where: max must be $shortest or more.');
    }
    if (options.contains('uuid') && low != null && low > 36) {
      throw SpecException('$where: a uuid has 36 letters.');
    }
    if (isUnique && (type == 'text' || type == 'bool' || values.isNotEmpty)) {
      throw SpecException(
        '$where: a text, a bool and a field with `in` can not be unique.',
      );
    }
    String? value = defaultValue;
    if (value == null) return;
    if (isNullable || isUnique) {
      throw SpecException(
        '$where: default can not be with nullable or unique.',
      );
    }
    bool valid;
    switch (dartType) {
      case 'String':
        valid = values.isNotEmpty
            ? values.contains(value)
            : _formats == 0 && _isInside(value.length, low, high);
      case 'bool':
        valid = value == 'true' || value == 'false';
      case 'DateTime':
        valid = false;
      default:
        num? number = dartType == 'int'
            ? int.tryParse(value)
            : double.tryParse(value);
        if (type == 'int') {
          low ??= minInt;
          high ??= maxInt;
        }
        valid =
            number != null && number.isFinite && _isInside(number, low, high);
    }
    if (!valid) {
      throw SpecException('$where: "$value" can not be the default.');
    }
  }

  /// the limits of an `int` column on Postgres and MySQL
  static const int minInt = -2147483648;
  static const int maxInt = 2147483647;

  static bool _isInside(num value, num? low, num? high) {
    return (low == null || value >= low) && (high == null || value <= high);
  }

  static num _number(String text, String where, {required bool whole}) {
    num? value = whole ? int.tryParse(text) : num.tryParse(text);
    if (value == null || !value.isFinite) {
      throw SpecException('$where: "$text" is not a number.');
    }
    return value;
  }
}

/// A part starts with a letter: dox_builder reads `address_1` back as
/// `address1`, and then the column is not there.
final RegExp _name = RegExp(r'^[a-z][a-z0-9]*(_[a-z][a-z0-9]*)*$');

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
