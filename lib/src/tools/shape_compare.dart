import 'dart:convert';

/// Compares the old and the new JSON Schema of one request or one answer.
///
/// Each value that one side sends must be one that the other side reads:
/// - request: the old client sends, the new app reads.
/// - answer: the new app sends, the old client reads.
///
/// A schema that does not tell enough is never a break.
class ShapeCompare {
  ShapeCompare(
    this.route,
    this.oldSchemas,
    this.newSchemas, {
    required this.answer,
    this.text = false,
  });

  /// the start of each line, like `GET /users`
  final String route;

  /// the named schemas, for a `$ref`
  final Map<String, dynamic> oldSchemas;
  final Map<String, dynamic> newSchemas;

  final bool answer;

  /// The values are in the URL. There each value is text, one value is also
  /// a list, and null does not exist.
  final bool text;

  final List<String> _breaks = <String>[];
  final List<String> _notes = <String>[];

  /// The pairs that are compared already, so a schema that holds itself
  /// ends. A map is only equal to itself.
  final Set<(Object?, Object?)> _seen = <(Object?, Object?)>{};

  /// The same for objects, so the fields of a class that is used at two
  /// places give one line, not two.
  final Set<(Object?, Object?)> _objects = <(Object?, Object?)>{};

  /// The limits of a value. True: a higher number accepts less.
  static const Map<String, bool> _limits = <String, bool>{
    'minimum': true,
    'exclusiveMinimum': true,
    'minLength': true,
    'minItems': true,
    'maximum': false,
    'exclusiveMaximum': false,
    'maxLength': false,
    'maxItems': false,
  };

  /// The same limit with another word: `> 0` is `>= 1` for an integer.
  static const Map<String, String> _twins = <String, String>{
    'minimum': 'exclusiveMinimum',
    'exclusiveMinimum': 'minimum',
    'maximum': 'exclusiveMaximum',
    'exclusiveMaximum': 'maximum',
  };

  void addTo(Set<String> breaks, Set<String> notes) {
    breaks.addAll(_breaks);
    notes.addAll(_notes);
  }

  /// Compares [old] with [now]. [at] is the place, like `answer.user`.
  /// Without [checkNull], null is not a break, because another line tells it.
  void compare(Object? old, Object? now, String at, {bool checkNull = true}) {
    if (!_seen.add((old, now))) return;
    List<_Shape>? before = _shapes(old, oldSchemas);
    List<_Shape>? after = _shapes(now, newSchemas);
    if (before == null) {
      if (!answer && after != null) _unknownRequest(after, at);
      return;
    }
    if (after == null) {
      // a request with no shape takes each value
      if (answer) _note(at, 'the app does not tell the shape now');
      return;
    }
    List<_Shape> sent = answer ? after : before;
    List<_Shape> read = answer ? before : after;
    bool sendsNull = _takeNull(sent);
    bool readsNull = _takeNull(read);
    if (sendsNull && !readsNull && checkNull && !text) {
      _break(at, answer ? 'can be null now' : 'can not be null now');
    }
    // the answer was always null: no client reads more from it
    if (answer && read.isEmpty) return;
    for (_Shape item in sent) {
      List<_Shape> found = _matches(item, read);
      if (found.isEmpty) {
        _break(at, 'changed from ${_kinds(before)} to ${_kinds(after)}');
        return;
      }
      if (found.length > 1) {
        _note(at, 'there is more than one possible shape');
        continue;
      }
      _inside(
        answer ? found.first : item,
        answer ? item : found.first,
        at,
        oneOfMany: sent.length > 1,
      );
    }
  }

  /// Removes null from [shapes]. True when it was there.
  bool _takeNull(List<_Shape> shapes) {
    int count = shapes.length;
    shapes.removeWhere(_Shape.isNull);
    return shapes.length < count;
  }

  /// The possible shapes of a value, or null when [schema] does not tell.
  /// [name] is the name of a schema behind a `$ref`, and [open] has the
  /// names on the way to it.
  List<_Shape>? _shapes(
    Object? schema,
    Map<String, dynamic> named, {
    String? name,
    Set<String> open = const <String>{},
  }) {
    if (schema is! Map<String, dynamic>) return null;
    Object? ref = schema[r'$ref'];
    if (ref is String) {
      String target = ref.split('/').last;
      if (open.contains(target)) return null;
      return _shapes(
        named[target],
        named,
        name: target,
        open: <String>{...open, target},
      );
    }
    Object? type = schema['type'];
    if (type is String) return <_Shape>[_Shape(type, schema, name)];
    if (type is List) {
      return <_Shape>[for (Object? one in type) _Shape('$one', schema, name)];
    }
    Object? options = schema['anyOf'] ?? schema['oneOf'];
    if (options is! List) return null;
    List<_Shape> shapes = <_Shape>[];
    for (Object? option in options) {
      List<_Shape>? some = _shapes(option, named, open: open);
      if (some == null) return null;
      shapes.addAll(some);
    }
    return shapes;
  }

  /// The shapes of [read] that take a value of the kind of [sent]. When
  /// one of them is the same as [sent], only that one.
  List<_Shape> _matches(_Shape sent, List<_Shape> read) {
    List<_Shape> same = <_Shape>[];
    List<_Shape> wide = <_Shape>[];
    for (_Shape item in _flat(sent, read)) {
      if (item.isSame(sent)) return <_Shape>[item];
      if (item.kind == sent.kind) {
        same.add(item);
      } else if (item.takes(sent, text: text)) {
        wide.add(item);
      }
    }
    return same.isEmpty ? wide : same;
  }

  /// In a URL, `?tag=a` is also a list with one item. So for a value that
  /// is no list, a list in [read] counts as its items.
  List<_Shape> _flat(_Shape sent, List<_Shape> read) {
    if (!text || sent.kind == 'array') return read;
    return <_Shape>[
      for (_Shape item in read)
        if (item.kind == 'array')
          // items with no shape take each value
          ...(_shapes(item.schema['items'], newSchemas) ??
              <_Shape>[_Shape(sent.kind, const <String, dynamic>{}, null)])
        else
          item,
    ];
  }

  String _kinds(List<_Shape> shapes) {
    if (shapes.isEmpty) return 'null';
    return <String>{for (_Shape shape in shapes) shape.kind}.join(' or ');
  }

  void _inside(_Shape old, _Shape now, String at, {required bool oneOfMany}) {
    if (!answer) _values(old, now, at);
    if (old.kind == 'array' && now.kind == 'array') {
      compare(old.schema['items'], now.schema['items'], '$at[]');
    } else if (old.kind == 'object' && now.kind == 'object') {
      if (!_objects.add((old.schema, now.schema))) return;
      if (old.values != null && now.values != null) {
        compare(old.values, now.values, '$at.*');
      }
      if (answer) {
        _answerFields(old, now, at, oneOfMany: oneOfMany);
      } else {
        _requestFields(old, now, at);
      }
    }
  }

  void _answerFields(
    _Shape old,
    _Shape now,
    String at, {
    required bool oneOfMany,
  }) {
    if (old.fields.isEmpty) return;
    if (now.fields.isEmpty) {
      return _note(at, 'the app does not tell the fields now');
    }
    bool tells = now.tellsMissing;
    if (!tells && old.required.isNotEmpty) {
      _note(at, 'the app does not tell if a field can be missing now');
    }
    for (MapEntry<String, dynamic> field in old.fields.entries) {
      String place = '$at.${field.key}';
      if (!now.fields.containsKey(field.key)) {
        if (now.isOpen) {
          _note(place, 'the app does not tell if the field is still there');
        } else {
          _break(place, oneOfMany ? 'can be missing now' : 'was removed');
        }
        continue;
      }
      bool missing =
          tells && old.hasAlways(field.key) && !now.hasAlways(field.key);
      if (missing) _break(place, 'can be missing or null now');
      compare(field.value, now.fields[field.key], place, checkNull: !missing);
    }
  }

  void _requestFields(_Shape old, _Shape now, String at) {
    if (old.fields.isEmpty) return _unknownRequest(<_Shape>[now], at);
    for (MapEntry<String, dynamic> field in now.fields.entries) {
      String place = '$at.${field.key}';
      bool required =
          now.required.contains(field.key) && !old.required.contains(field.key);
      if (!old.fields.containsKey(field.key)) {
        if (required) _break(place, 'is a new required field');
        continue;
      }
      if (required) _break(place, 'is required now');
      compare(old.fields[field.key], field.value, place, checkNull: !required);
    }
    if (now.schema['additionalProperties'] != false) return;
    for (String key in old.fields.keys) {
      if (!now.fields.containsKey(key)) {
        _break('$at.$key', 'is not accepted now');
      }
    }
  }

  /// The file does not tell what the app read here before.
  void _unknownRequest(List<_Shape> after, String at) {
    for (_Shape shape in after) {
      if (shape.required.isEmpty) continue;
      _note(
        at,
        'the file does not tell the old fields. Required now: '
        '${shape.required.join(', ')}',
      );
    }
  }

  /// Finds values that the new app refuses and the old one did not.
  void _values(_Shape old, _Shape now, String at) {
    Set<String>? before = old.choices;
    Set<String>? after = now.choices;
    if (after != null) {
      if (before == null) {
        _break(at, 'takes only ${after.join(', ')} now');
      } else if (!after.containsAll(before)) {
        String gone = before.difference(after).join(', ');
        _break(at, 'does not take $gone now');
      }
    }
    if (after != null || before != null) return;
    for (MapEntry<String, bool> limit in _limits.entries) {
      String key = limit.key;
      Object? from = old.schema[key];
      Object? to = now.schema[key];
      if (to is! num || (from == null && old.schema[_twins[key]] != null)) {
        continue;
      }
      // a required text is never empty, with or without this limit
      if (from == null && key == 'minLength' && to <= 1) continue;
      if (from is! num) {
        _break(at, 'has a new limit: $key $to');
      } else if (limit.value ? to > from : to < from) {
        _break(at, 'has a new limit: $key $to, before $from');
      }
    }
    for (String key in const <String>['format', 'pattern']) {
      Object? from = old.schema[key];
      Object? to = now.schema[key];
      // a date and a file are kinds of their own
      if (to == null || from == to || now.kind != 'string') continue;
      if (from != null) {
        _note(at, 'the $key changed from $from to $to');
      } else if (old.kind == 'string') {
        _break(at, 'has a new rule: $key $to');
      }
    }
  }

  void _break(String at, String change) {
    _breaks.add('$route: $at $change');
  }

  void _note(String at, String reason) {
    _notes.add('$route: $at, $reason');
  }
}

/// One possible shape of a value: a JSON Schema with one type.
class _Shape {
  _Shape(String type, this.schema, this.name) : kind = _kind(type, schema);

  /// The type. A date and a file are texts in JSON Schema, but a client
  /// reads and writes them in another way.
  final String kind;

  final Map<String, dynamic> schema;

  /// the name when it comes from a `$ref`
  final String? name;

  static String _kind(String type, Map<String, dynamic> schema) {
    if (type != 'string') return type;
    return switch (schema['format']) {
      'date-time' => 'date-time',
      'binary' => 'file',
      _ => type,
    };
  }

  static bool isNull(_Shape shape) {
    return shape.kind == 'null';
  }

  static const Set<String> _single = <String>{
    'string',
    'integer',
    'number',
    'boolean',
    'date-time',
  };

  /// True when a reader of this shape can read each value of [sent].
  bool takes(_Shape sent, {required bool text}) {
    if (kind == 'number') return sent.kind == 'integer';
    if (kind != 'string') return false;
    return text ? _single.contains(sent.kind) : sent.kind == 'date-time';
  }

  /// True for the same class, or the same schema.
  bool isSame(_Shape other) {
    if (kind != other.kind) return false;
    if (name != null && other.name != null) return name == other.name;
    return jsonEncode(schema) == jsonEncode(other.schema);
  }

  late final Map<String, dynamic> fields = _fields();

  Map<String, dynamic> _fields() {
    Object? fields = schema['properties'];
    return fields is Map<String, dynamic> ? fields : const <String, dynamic>{};
  }

  /// The names in `required`.
  late final Set<String> required = _required();

  Set<String> _required() {
    Object? names = schema['required'];
    return <String>{
      if (names is List)
        for (Object? name in names) '$name',
    };
  }

  /// True when an answer always has the field [key]. A field of a DTO with
  /// a default is not in `required`, but the answer has it.
  bool hasAlways(String key) {
    Object? field = fields[key];
    return required.contains(key) ||
        (field is Map && field.containsKey('default'));
  }

  /// False for a model: its schema never has a `required`. A DTO with no
  /// required field has a title.
  bool get tellsMissing {
    return required.isNotEmpty || name == null || schema.containsKey('title');
  }

  /// True when there can be fields that the schema does not name.
  bool get isOpen {
    Object? more = schema['additionalProperties'];
    return more != null && more != false;
  }

  /// The schema of each value of a map, or null.
  Object? get values {
    Object? more = schema['additionalProperties'];
    return more is Map ? more : null;
  }

  /// The values of an enum as text, or null when each value is possible.
  Set<String>? get choices {
    Object? values = schema.containsKey('const')
        ? <Object?>[schema['const']]
        : schema['enum'];
    if (values is! List) return null;
    return <String>{
      for (Object? value in values)
        if (value != null) '$value',
    };
  }
}
