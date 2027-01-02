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

  /// The limits of a value: the key, the key of the same limit without the
  /// number itself, and 1 when a higher number accepts less, else -1.
  static const List<(String, String?, int)> _limits = <(String, String?, int)>[
    ('minimum', 'exclusiveMinimum', 1),
    ('maximum', 'exclusiveMaximum', -1),
    ('minLength', null, 1),
    ('maxLength', null, -1),
    ('minItems', null, 1),
    ('maxItems', null, -1),
  ];

  /// How many [_try] calls are open.
  int _tries = 0;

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
      // a request value with no shape takes each value, but fields can be gone
      if (answer || before.any(_Shape.hasFields)) {
        _note(at, 'the app does not tell the shape now');
      }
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
        _try(item, found, at, oneOfMany: sent.length > 1);
        continue;
      }
      _inside(
        answer ? found.first : item,
        answer ? item : found.first,
        at,
        oneOfMany: sent.length > 1,
      );
    }
    if (answer && read.length > 1) {
      _goneFields(read, sent, at);
      _fieldTypes(read, sent, at);
    }
  }

  /// Finds fields that only some of the [old] shapes had, and no shape of
  /// [now] has. `{ok, mail}` fits the old `{ok}`, but the `email` of the old
  /// `{ok, email}` is gone.
  void _goneFields(List<_Shape> old, List<_Shape> now, String at) {
    Set<String> gone = <String>{for (_Shape shape in old) ...shape.fields.keys};
    // with fewer shapes, the case of the fields can be gone too
    bool clear = now.length >= old.length;
    for (_Shape shape in now) {
      gone.removeAll(shape.fields.keys);
      if (shape.kind != 'object') continue;
      if (shape.isOpen || shape.fields.isEmpty) clear = false;
    }
    for (String key in gone) {
      String place = '$at.$key';
      if (_hasBreak(place)) continue;
      if (clear) {
        _break(place, 'was removed');
      } else {
        _note(place, 'no shape that the app tells has the field now');
      }
    }
  }

  /// Compares each field with all the types that it had before. A new
  /// `{ok, email: integer}` fits the old `{ok}`, but each old shape with an
  /// `email` had a string.
  void _fieldTypes(List<_Shape> old, List<_Shape> now, String at) {
    // the limit also ends a schema that holds itself
    if (_tries > 2) return;
    _tries++;
    for (String key in <String>{for (_Shape one in old) ...one.fields.keys}) {
      List<Object?> after = _typesOf(key, now);
      if (after.isEmpty || _hasBreak('$at.$key')) continue;
      compare(
        <String, dynamic>{'anyOf': _typesOf(key, old)},
        <String, dynamic>{'anyOf': after},
        '$at.$key',
      );
    }
    _tries--;
  }

  List<Object?> _typesOf(String key, List<_Shape> shapes) {
    return <Object?>[
      for (_Shape shape in shapes)
        if (shape.fields.containsKey(key)) shape.fields[key],
    ];
  }

  bool _hasBreak(String at) {
    for (String line in _breaks) {
      if (line.startsWith('$route: $at ')) return true;
    }
    return false;
  }

  /// Compares [sent] with each shape of [found]. It is a break only when
  /// none of them fits. Then the lines are for the one with the most
  /// fields of [sent].
  void _try(
    _Shape sent,
    List<_Shape> found,
    String at, {
    required bool oneOfMany,
  }) {
    // ponytail: each level compares all pairs, so a union in a union in a
    // union is only a note
    if (_tries > 2) return _note(at, 'there are too many possible shapes');
    ShapeCompare? best;
    ShapeCompare? unclear;
    int most = -1;
    for (_Shape item in found) {
      ShapeCompare trial = ShapeCompare(
        route,
        oldSchemas,
        newSchemas,
        answer: answer,
        text: text,
      );
      trial._tries = _tries + 1;
      trial._seen.addAll(_seen);
      trial._objects.addAll(_objects);
      trial._inside(
        answer ? item : sent,
        answer ? sent : item,
        at,
        oneOfMany: oneOfMany,
      );
      if (trial._breaks.isEmpty) {
        if (trial._notes.isEmpty) return;
        unclear ??= trial;
      }
      int shared = sent.fields.keys.where(item.fields.containsKey).length;
      if (shared > most) {
        most = shared;
        best = trial;
      }
    }
    ShapeCompare result = unclear ?? best!;
    _breaks.addAll(result._breaks);
    _notes.addAll(result._notes);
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
    if (!now.schema.containsKey('properties')) {
      return _note(at, 'the app does not tell the fields now');
    }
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
    for (String key in old.fields.keys) {
      if (now.fields.containsKey(key)) continue;
      // the app drops the value, or refuses the request
      if (now.isOpen) {
        _note('$at.$key', 'the app does not tell if it still reads the field');
      } else {
        _break('$at.$key', 'was removed');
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
    for ((String, String?, int) limit in _limits) {
      _limit(old, now, at, limit);
    }
    for (String key in const <String>[
      'format',
      'pattern',
      'uniqueItems',
      'not',
      'contentMediaType',
    ]) {
      Object? from = old.schema[key];
      Object? to = now.schema[key];
      // the format of a date and of a file is the kind
      if (key == 'format' && now.kind != 'string') continue;
      if (to == null || '$from' == '$to') continue;
      if (from != null) {
        _note(at, 'the $key changed from $from to $to');
      } else if (old.kind == now.kind) {
        _break(at, 'has a new rule: $key $to');
      }
    }
  }

  void _limit(_Shape old, _Shape now, String at, (String, String?, int) limit) {
    // `> 0` is `>= 1` for an integer
    bool whole = old.kind == 'integer';
    (num, bool, String)? from = old.limit(limit, whole: whole);
    (num, bool, String)? to = now.limit(limit, whole: whole);
    if (to == null) return;
    if (from == null) {
      // a required text is never empty, with or without this limit
      if (limit.$1 == 'minLength' && to.$1 <= 1) return;
      return _break(at, 'has a new limit: ${to.$3}');
    }
    if (_Shape.isTighter(to, from, limit.$3)) {
      _break(at, 'has a new limit: ${to.$3}, before ${from.$3}');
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

  static bool hasFields(_Shape shape) {
    return shape.fields.isNotEmpty;
  }

  /// The number of [key], true when the number itself is refused, and the
  /// text for the output. Null when there is no such limit. With [whole],
  /// the values are integers, so the number is the first one that passes.
  (num, bool, String)? limit(
    (String, String?, int) key, {
    required bool whole,
  }) {
    (num, bool, String)? result;
    for (String? name in <String?>[key.$1, key.$2]) {
      Object? value = name == null ? null : schema[name];
      if (value is! num) continue;
      bool open = name == key.$2;
      num first = value;
      if (whole) {
        first = key.$3 > 0 ? value.ceil() : value.floor();
        if (open && first == value) first += key.$3;
        open = false;
      }
      (num, bool, String) found = (first, open, '$name $value');
      if (result == null || isTighter(found, result, key.$3)) result = found;
    }
    return result;
  }

  /// True when the limit [a] accepts less than [b].
  static bool isTighter(
    (num, bool, String) a,
    (num, bool, String) b,
    int direction,
  ) {
    if (a.$1 == b.$1) return a.$2 && !b.$2;
    return direction > 0 ? a.$1 > b.$1 : a.$1 < b.$1;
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
