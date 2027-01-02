import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dox/src/command_registry.dart';
import 'package:dox/src/tools/contract_compare.dart';
import 'package:dox/src/tools/describe.dart';
import 'package:dox/src/tools/describe_check.dart';
import 'package:dox/src/tools/route_list.dart';
import 'package:test/test.dart';

typedef Json = Map<String, dynamic>;

const Json text = <String, dynamic>{'type': 'string'};
const Json textOrNull = <String, dynamic>{
  'type': <String>['string', 'null'],
};
const Json integer = <String, dynamic>{'type': 'integer'};
const Json number = <String, dynamic>{'type': 'number'};
const Json date = <String, dynamic>{'type': 'string', 'format': 'date-time'};

/// gives fixed routes, with no run of an app
class _FakeRoutes extends RouteList {
  _FakeRoutes(this.result);

  final LoadedRoutes? result;

  @override
  Future<LoadedRoutes?> load(String command, {bool docs = false}) async {
    if (result == null) exitCode = 1;
    return result;
  }
}

Json object(Json fields, {List<String>? required, Json more = const {}}) {
  return <String, dynamic>{
    'type': 'object',
    'properties': fields,
    'required': required ?? fields.keys.toList(),
    ...more,
  };
}

Json list(Json items) => <String, dynamic>{'type': 'array', 'items': items};

Json choice(List<String> values) {
  return <String, dynamic>{'type': 'string', 'enum': values};
}

Json ref(String name) => <String, dynamic>{r'$ref': '#/schemas/$name'};

Json route(String method, String path, [Json shape = const {}]) {
  return <String, dynamic>{'method': method, 'path': path, ...shape};
}

Json app(List<Json> routes, [Json schemas = const {}]) {
  // like a real file: each schema is a map of its own
  return jsonDecode(
    jsonEncode(<String, dynamic>{'routes': routes, 'schemas': schemas}),
  ) as Json;
}

ContractCompare check(Json before, Json after) {
  return ContractCompare(before, after)..run();
}

ContractCompare routes(List<Json> before, List<Json> after) {
  return check(app(before), app(after));
}

ContractCompare answers(
  Json? before,
  Json? after, {
  Json old = const {},
  Json now = const {},
}) {
  return check(
    app(<Json>[
      route('GET', '/a', <String, dynamic>{'response': ?before}),
    ], old),
    app(<Json>[
      route('GET', '/a', <String, dynamic>{'response': ?after}),
    ], now),
  );
}

ContractCompare requests(
  Json? before,
  Json? after, {
  String place = 'body',
  Json old = const {},
  Json now = const {},
}) {
  Json shape(Json? request) => <String, dynamic>{
    'request': ?request,
    if (request != null) 'request_in': place,
  };
  return check(
    app(<Json>[route('POST', '/a', shape(before))], old),
    app(<Json>[route('POST', '/a', shape(after))], now),
  );
}

ContractCompare params(Json? before, Json? after) {
  Json shape(String name, Json? schema) => <String, dynamic>{
    'params': <Json>[
      <String, dynamic>{'name': name, 'schema': ?schema},
    ],
  };
  return routes(
    <Json>[route('GET', '/a/{id}', shape('id', before))],
    <Json>[route('GET', '/a/{key}', shape('key', after))],
  );
}

void expectSafe(ContractCompare result) {
  expect(result.breaks, isEmpty);
  expect(result.notes, isEmpty);
}

void main() {
  group('routes', () {
    test('a removed route is a break, a new one is safe', () {
      List<Json> one = <Json>[route('GET', '/a')];
      List<Json> two = <Json>[...one, route('POST', '/a')];
      expect(routes(two, one).breaks, <String>[
        'POST /a: the route was removed',
      ]);
      expectSafe(routes(one, two));
    });

    test('another param name is the same route', () {
      expectSafe(
        routes(
          <Json>[route('GET', '/users/{id}/posts')],
          <Json>[route('GET', '/users/{user}/posts')],
        ),
      );
    });

    test('an optional param is two URLs', () {
      List<Json> optional = <Json>[route('GET', '/hi/{name?}')];
      List<Json> both = <Json>[route('GET', '/hi'), route('GET', '/hi/{who}')];
      expectSafe(routes(optional, both));
      expectSafe(routes(both, optional));
      expect(
        routes(optional, <Json>[route('GET', '/hi/{name}')]).breaks.single,
        'GET /hi/{name?}: the optional part of the path changed',
      );
      expectSafe(
        routes(
          <Json>[route('GET', '/{x?}')],
          <Json>[route('GET', '/'), route('GET', '/{x}')],
        ),
      );
    });

    test('a wider route takes the same URLs, a smaller one does not', () {
      List<Json> one = <Json>[route('GET', '/f/{name}')];
      List<Json> rest = <Json>[route('GET', '/f/{path*}')];
      expectSafe(routes(one, rest));
      expect(routes(rest, one).breaks, hasLength(1));
      List<Json> domain = <Json>[route('GET', 'api.x.com/f/{name}')];
      expectSafe(routes(domain, one));
      expect(routes(one, domain).breaks, hasLength(1));
    });

    test('a fallback is no part of the contract', () {
      expectSafe(routes(<Json>[route('FALLBACK', '/')], <Json>[]));
    });
  });

  group('answer', () {
    Json user = object(<String, dynamic>{'id': integer, 'name': text});

    test('a removed field is a break, a new one is safe', () {
      Json less = object(<String, dynamic>{'id': integer});
      expect(answers(user, less).breaks, <String>[
        'GET /a: answer.name was removed',
      ]);
      expectSafe(answers(less, user));
    });

    test('another type is a break', () {
      expect(answers(integer, text).breaks, <String>[
        'GET /a: answer changed from integer to string',
      ]);
      expect(answers(date, text).breaks, hasLength(1));
      // each integer is a number, each date is a text
      expectSafe(answers(number, integer));
      expectSafe(answers(text, date));
      expect(answers(integer, number).breaks, hasLength(1));
      expect(answers(list(text), text).breaks, hasLength(1));
    });

    test('null and missing', () {
      expect(answers(text, textOrNull).breaks, <String>[
        'GET /a: answer can be null now',
      ]);
      expectSafe(answers(textOrNull, text));
      expectSafe(answers(textOrNull, textOrNull));
      Json maybe = object(
        <String, dynamic>{'id': integer, 'name': textOrNull},
        required: <String>['id'],
      );
      // one line, not two
      expect(answers(user, maybe).breaks, <String>[
        'GET /a: answer.name can be missing or null now',
      ]);
      expectSafe(answers(maybe, user));
    });

    test('a field with a default is always in the answer', () {
      Json now = object(
        <String, dynamic>{
          'id': integer,
          'name': <String, dynamic>{'type': 'string', 'default': ''},
        },
        required: <String>['id'],
      );
      expectSafe(answers(user, now));
    });

    test('a model does not tell if a field can be missing', () {
      Json model = <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{'id': integer, 'name': text},
      };
      ContractCompare result = answers(
        user,
        ref('User'),
        now: <String, dynamic>{'User': model},
      );
      expect(result.breaks, isEmpty);
      expect(result.notes, hasLength(1));
      // a DTO has a title, so it does tell
      result = answers(
        user,
        ref('User'),
        now: <String, dynamic>{
          'User': <String, dynamic>{...model, 'title': 'User'},
        },
      );
      expect(result.breaks, hasLength(2));
    });

    test('values of an enum and limits are safe', () {
      expectSafe(answers(choice(<String>['a']), choice(<String>['a', 'b'])));
      expectSafe(answers(choice(<String>['a']), text));
      expectSafe(
        answers(text, <String, dynamic>{'type': 'string', 'maxLength': 3}),
      );
    });

    test('a shape that is not known is no break', () {
      expectSafe(answers(null, user));
      expectSafe(answers(const <String, dynamic>{}, user));
      for (Json? now in <Json?>[
        null,
        const <String, dynamic>{},
        const <String, dynamic>{'type': 'object'},
        ref('Gone'),
        object(
          <String, dynamic>{'id': integer},
          more: <String, dynamic>{'additionalProperties': true},
        ),
      ]) {
        ContractCompare result = answers(user, now);
        expect(result.breaks, isEmpty, reason: '$now');
        expect(result.notes, hasLength(1), reason: '$now');
      }
    });

    test('behind a ref, in a list, in a map and nested', () {
      Json old = <String, dynamic>{'User': user};
      Json now = <String, dynamic>{
        'User2': object(<String, dynamic>{'id': integer}),
      };
      // another class name is no break
      expect(
        answers(
          object(<String, dynamic>{'items': list(ref('User'))}),
          object(<String, dynamic>{'items': list(ref('User2'))}),
          old: old,
          now: now,
        ).breaks,
        <String>['GET /a: answer.items[].name was removed'],
      );
      expect(
        answers(
          <String, dynamic>{
            'type': 'object',
            'additionalProperties': ref('User'),
          },
          <String, dynamic>{
            'type': 'object',
            'additionalProperties': ref('User2'),
          },
          old: old,
          now: now,
        ).breaks,
        <String>['GET /a: answer.*.name was removed'],
      );
    });

    test('a schema that holds itself ends', () {
      Json tree(Json fields) => <String, dynamic>{
        'Tree': object(<String, dynamic>{
          ...fields,
          'parent': <String, dynamic>{
            'anyOf': <Json>[
              ref('Tree'),
              <String, dynamic>{'type': 'null'},
            ],
          },
          'children': list(ref('Tree')),
        }),
        // not an object, and it holds itself
        'Any': <String, dynamic>{
          'anyOf': <Json>[text, list(ref('Any'))],
        },
        'Loop': ref('Loop'),
      };
      Json old = tree(<String, dynamic>{'id': integer, 'name': text});
      Json now = tree(<String, dynamic>{'id': integer});
      expect(
        answers(ref('Tree'), ref('Tree'), old: old, now: now).breaks,
        <String>['GET /a: answer.name was removed'],
      );
      expectSafe(answers(ref('Any'), ref('Any'), old: old, now: now));
      expectSafe(answers(ref('Loop'), ref('Loop'), old: old, now: now));
    });

    test('one of more shapes', () {
      Json any(List<Json> options) => <String, dynamic>{'anyOf': options};
      Json error = object(<String, dynamic>{'error': text});
      expectSafe(answers(any(<Json>[user, error]), any(<Json>[error, user])));
      // a shape is gone: maybe with its case, maybe the fields have a new name
      ContractCompare less = answers(any(<Json>[user, error]), user);
      expect(less.breaks, isEmpty);
      expect(less.notes.single, contains('error'));
      expect(answers(user, any(<Json>[user, error])).breaks, <String>[
        'GET /a: answer.id can be missing now',
        'GET /a: answer.name can be missing now',
      ]);
      expect(answers(text, any(<Json>[text, integer])).breaks, <String>[
        'GET /a: answer changed from string to string or integer',
      ]);
    });

    test('a rename in one of more shapes', () {
      Json any(List<Json> options) => <String, dynamic>{'anyOf': options};
      Json error = object(<String, dynamic>{'error': text});
      Json now = object(<String, dynamic>{'id': integer, 'title': text});
      ContractCompare result = answers(
        any(<Json>[error, user]),
        any(<Json>[error, now]),
      );
      expect(result.breaks, <String>['GET /a: answer.name can be missing now']);
      expect(result.notes, isEmpty);
      // it still fits one of the old shapes
      Json more = object(<String, dynamic>{
        'id': integer,
        'name': text,
        'x': text,
      });
      expectSafe(answers(any(<Json>[error, user]), any(<Json>[error, more])));
      // it can fit, so it is not clear
      Json open = object(
        <String, dynamic>{'id': integer},
        more: <String, dynamic>{'additionalProperties': true},
      );
      result = answers(any(<Json>[error, user]), any(<Json>[error, open]));
      expect(result.breaks, isEmpty);
      expect(result.notes, isNotEmpty);
    });

    test('a rename, when the new shape also fits a smaller old one', () {
      Json any(List<Json> options) => <String, dynamic>{'anyOf': options};
      Json ok = object(<String, dynamic>{'ok': text});
      Json empty = object(<String, dynamic>{});
      Json email(String key, String field) {
        return object(<String, dynamic>{key: text, field: text});
      }

      ContractCompare result = answers(
        any(<Json>[ok, email('ok', 'email')]),
        any(<Json>[ok, email('ok', 'emailAddress')]),
      );
      expect(result.breaks, <String>['GET /a: answer.email was removed']);
      expect(result.notes, isEmpty);
      // an object with no known fields can have each field
      result = answers(
        any(<Json>[empty, email('id', 'email')]),
        any(<Json>[empty, email('id', 'emailAddress')]),
      );
      expect(result.breaks, isEmpty);
      expect(result.notes.single, contains('email'));
      expectSafe(
        answers(
          any(<Json>[ok, email('ok', 'email')]),
          any(<Json>[email('ok', 'email'), ok, email('ok', 'x')]),
        ),
      );
    });

    test('a new type in one of more shapes', () {
      Json any(List<Json> options) => <String, dynamic>{'anyOf': options};
      Json ok = object(<String, dynamic>{'ok': text});
      Json email(Json type) {
        return object(<String, dynamic>{'ok': text, 'email': type});
      }

      // it still fits the old shape with only `ok`
      expect(
        answers(
          any(<Json>[ok, email(text)]),
          any(<Json>[ok, email(integer)]),
        ).breaks,
        <String>['GET /a: answer.email changed from string to integer'],
      );
      // the old client knows both types
      expectSafe(
        answers(
          any(<Json>[ok, email(text), email(integer)]),
          any(<Json>[ok, email(integer), email(text)]),
        ),
      );
    });

    test('shapes in shapes that hold themselves end', () {
      Json node(String field) => <String, dynamic>{
        'Node': <String, dynamic>{
          'anyOf': <Json>[
            for (String key in <String>['a', 'b', 'c'])
              object(<String, dynamic>{
                key: ref('Node'),
                '$key-list': list(ref('Node')),
                field: text,
              }),
          ],
        },
      };
      ContractCompare result = answers(
        ref('Node'),
        ref('Node'),
        old: node('x'),
        now: node('y'),
      );
      expect(result.breaks, isNotEmpty);
    });
  });

  group('request', () {
    Json one = object(<String, dynamic>{'title': text});

    test('a new required field is a break, an optional one is safe', () {
      Json fields = <String, dynamic>{'title': text, 'age': integer};
      expect(requests(one, object(fields)).breaks, <String>[
        'POST /a: body.age is a new required field',
      ]);
      expectSafe(requests(one, object(fields, required: <String>['title'])));
    });

    test('an optional field that is required now, and the other way', () {
      Json optional = object(<String, dynamic>{
        'title': textOrNull,
      }, required: <String>[]);
      expect(requests(optional, one).breaks, <String>[
        'POST /a: body.title is required now',
      ]);
      expectSafe(requests(one, optional));
    });

    test('null', () {
      expect(requests(textOrNull, text).breaks, <String>[
        'POST /a: body can not be null now',
      ]);
      expectSafe(requests(text, textOrNull));
      // a URL has no null
      expectSafe(requests(textOrNull, text, place: 'query'));
    });

    test('a removed field is a break, also when the app only drops it', () {
      Json two = object(<String, dynamic>{
        'title': text,
        'age': integer,
      }, required: <String>[]);
      Json renamed = object(<String, dynamic>{
        'title': text,
        'years': integer,
      }, required: <String>[]);
      for (String place in <String>['body', 'query']) {
        expect(requests(two, renamed, place: place).breaks, <String>[
          'POST /a: $place.age was removed',
        ]);
      }
      Json strict = object(
        <String, dynamic>{'title': text},
        more: <String, dynamic>{'additionalProperties': false},
      );
      expect(
        requests(two, strict).breaks,
        contains('POST /a: body.age was removed'),
      );
      // the app does not tell which fields it reads
      for (Json? now in <Json?>[
        null,
        const <String, dynamic>{},
        const <String, dynamic>{'type': 'object'},
        object(
          <String, dynamic>{'title': text},
          required: <String>[],
          more: <String, dynamic>{'additionalProperties': true},
        ),
      ]) {
        ContractCompare result = requests(two, now);
        expect(result.breaks, isEmpty, reason: '$now');
        expect(result.notes, hasLength(1), reason: '$now');
      }
    });

    test('another type', () {
      expect(requests(number, integer).breaks, hasLength(1));
      expectSafe(requests(integer, number));
      expect(requests(integer, text).breaks, hasLength(1));
      // in the URL each value is text, and one value is also a list
      expectSafe(requests(integer, text, place: 'query'));
      expectSafe(requests(text, list(text), place: 'query'));
      expectSafe(
        requests(text, list(const <String, dynamic>{}), place: 'query'),
      );
      expect(
        requests(text, list(integer), place: 'query').breaks,
        hasLength(1),
      );
      expect(requests(text, integer, place: 'query').breaks, <String>[
        'POST /a: query changed from string to integer',
      ]);
    });

    test('values of an enum', () {
      Json a = choice(<String>['a']);
      Json ab = choice(<String>['a', 'b']);
      expect(requests(ab, a).breaks, <String>[
        'POST /a: body does not take b now',
      ]);
      expectSafe(requests(a, ab));
      expect(requests(text, a).breaks, <String>[
        'POST /a: body takes only a now',
      ]);
      expectSafe(requests(a, text));
    });

    test('limits and rules', () {
      Json max(int value) => <String, dynamic>{...text, 'maxLength': value};
      expect(requests(max(9), max(5)).breaks, <String>[
        'POST /a: body has a new limit: maxLength 5, before maxLength 9',
      ]);
      expect(requests(text, max(5)).breaks, hasLength(1));
      expectSafe(requests(max(5), max(9)));
      expectSafe(requests(max(5), text));
      expectSafe(requests(text, <String, dynamic>{...text, 'minLength': 1}));
      // `>= 1` and `> 0`
      expectSafe(
        requests(
          <String, dynamic>{...integer, 'minimum': 1},
          <String, dynamic>{...integer, 'exclusiveMinimum': 0},
        ),
      );
      Json limit(Json type, String key, num value) {
        return <String, dynamic>{...type, key: value};
      }

      expect(
        requests(
          limit(integer, 'minimum', 1),
          limit(integer, 'exclusiveMinimum', 100),
        ).breaks,
        <String>[
          'POST /a: body has a new limit: exclusiveMinimum 100, '
              'before minimum 1',
        ],
      );
      expect(
        requests(
          limit(number, 'maximum', 5),
          limit(number, 'exclusiveMaximum', 5),
        ).breaks,
        hasLength(1),
      );
      expectSafe(
        requests(
          limit(number, 'exclusiveMaximum', 5),
          limit(number, 'maximum', 5),
        ),
      );
      Json not = <String, dynamic>{
        ...text,
        'not': <String, dynamic>{
          'enum': <String>['root'],
        },
      };
      Json unique = <String, dynamic>{...list(text), 'uniqueItems': true};
      Json file = <String, dynamic>{'type': 'string', 'format': 'binary'};
      Json image = <String, dynamic>{...file, 'contentMediaType': 'image/*'};
      for ((Json, Json) pair in <(Json, Json)>[
        (text, not),
        (list(text), unique),
        (file, image),
      ]) {
        expect(requests(pair.$1, pair.$2).breaks, hasLength(1));
        expectSafe(requests(pair.$2, pair.$1));
        expectSafe(requests(pair.$2, pair.$2));
      }
      Json rule(String value) => <String, dynamic>{...text, 'format': value};
      expect(requests(text, rule('email')).breaks, <String>[
        'POST /a: body has a new rule: format email',
      ]);
      expectSafe(requests(rule('email'), text));
      ContractCompare result = requests(rule('email'), rule('uri'));
      expect(result.breaks, isEmpty);
      expect(result.notes, hasLength(1));
    });

    test('the file does not tell the old fields: no break, but a line', () {
      for (Json? old in <Json?>[
        null,
        const <String, dynamic>{},
        const <String, dynamic>{'type': 'object'},
      ]) {
        ContractCompare result = requests(old, one);
        expect(result.breaks, isEmpty);
        expect(result.notes.single, contains('Required now: title'));
      }
      // one value with no shape takes each value
      expectSafe(requests(text, const <String, dynamic>{}));
    });

    test('the fields move from the query to the body', () {
      Json shape(String place) => <String, dynamic>{
        'request': one,
        'request_in': place,
      };
      expect(
        routes(
          <Json>[route('POST', '/a', shape('query'))],
          <Json>[route('POST', '/a', shape('body'))],
        ).breaks,
        <String>['POST /a: the fields moved from the query to the body'],
      );
    });

    test('a path param, also with another name', () {
      expect(params(text, integer).breaks, <String>[
        'GET /a/{id}: path.id changed from string to integer',
      ]);
      expectSafe(params(integer, text));
      expectSafe(params(null, integer));
      expectSafe(params(integer, null));
    });

    test('behind a ref, in a list, and a schema that holds itself', () {
      Json item(List<String> required) => <String, dynamic>{
        'Item': object(<String, dynamic>{
          'sku': text,
          'parts': list(ref('Item')),
        }, required: required),
      };
      Json body = object(<String, dynamic>{'items': list(ref('Item'))});
      expect(
        requests(
          body,
          body,
          old: item(<String>[]),
          now: item(<String>['sku']),
        ).breaks,
        <String>['POST /a: body.items[].sku is required now'],
      );
      expectSafe(
        requests(body, body, old: item(<String>['sku']), now: item(<String>[])),
      );
    });
  });

  group('command', () {
    late Directory tempDir;
    late Directory originalCwd;
    late StringBuffer err;

    void write(String path, String text) {
      File(path)
        ..createSync(recursive: true)
        ..writeAsStringSync(text);
    }

    LoadedRoutes loaded([Json? response]) {
      return LoadedRoutes.fromJson(<String, dynamic>{
        'routes': <dynamic>[
          <String, dynamic>{
            'method': 'GET',
            'path': '/a',
            'middleware': <dynamic>[],
            'response': response,
          },
        ],
        'schemas': <String, dynamic>{
          'A': object(<String, dynamic>{'x': text}),
        },
      });
    }

    /// run [body], give what it printed
    Future<String> printed(Future<void> Function() body) async {
      StringBuffer out = StringBuffer();
      await runZoned(
        body,
        zoneSpecification: ZoneSpecification(
          print: (Zone self, ZoneDelegate parent, Zone zone, String line) {
            out.writeln(line);
          },
        ),
      );
      return out.toString();
    }

    Future<String> run(LoadedRoutes? now) {
      Describe describe = Describe(err: err, routes: _FakeRoutes(now));
      return printed(
        () =>
            DescribeCheck(err: err, describe: describe).run(<String>['a.json']),
      );
    }

    Json file(Json response, {Object? format = Describe.format}) {
      return <String, dynamic>{
        'dox': <String, dynamic>{'describe': format, 'stale': true},
        'routes': <Json>[
          route('GET', '/a', <String, dynamic>{'response': response}),
        ],
        'schemas': <String, dynamic>{},
      };
    }

    setUp(() {
      originalCwd = Directory.current;
      tempDir = Directory.systemTemp.createTempSync('dox_check_test_');
      Directory.current = tempDir;
      err = StringBuffer();
      write('pubspec.yaml', 'name: blog\n');
      write('lib/config/app.dart', '');
      write('lib/generated/openapi.g.dart', '');
    });

    tearDown(() {
      exitCode = 0;
      Directory.current = originalCwd;
      tempDir.deleteSync(recursive: true);
    });

    test('is registered and needs one file', () {
      expect(
        CommandRegistry.findCommand('describe:check')!.validateArgs(<String>[]),
        isFalse,
      );
    });

    test('a break gives exit code 1 and tells what to do', () async {
      write('a.json', jsonEncode(file(text)));
      String out = await run(loaded(integer));
      expect(out, contains('GET /a: answer changed from string to integer'));
      expect(out, contains('dox describe routes --pretty > a.json'));
      expect(exitCode, 1);
    });

    test('the output of `dox describe` of the same app: no break', () async {
      LoadedRoutes now = loaded(<String, dynamic>{
        r'$ref': '#/components/schemas/A',
      });
      for (List<String> args in <List<String>>[
        <String>['routes', '--pretty'],
        // the whole app, with more parts
        <String>[],
      ]) {
        String saved = await printed(
          () => Describe(err: err, routes: _FakeRoutes(now)).run(args),
        );
        write('a.json', saved);
        expect(await run(now), contains('No breaks'));
        expect(err.toString(), isEmpty);
        expect(exitCode, 0);
      }
    });

    test('a file that is missing or wrong', () async {
      Future<void> fails(String message) async {
        exitCode = 0;
        err.clear();
        expect(await run(loaded()), isEmpty);
        expect(err.toString(), contains(message));
        expect(exitCode, 1);
      }

      await fails('There is no file a.json');
      write('a.json', '<<<<<<< HEAD');
      await fails('a.json is not JSON');
      for (String other in <String>['[]', '{"openapi":"3.1.0"}']) {
        write('a.json', other);
        await fails('is not the output of `dox describe`');
      }
      write('a.json', jsonEncode(file(text, format: Describe.format + 1)));
      await fails('newer dox CLI');
      for (String routes in <String>['null', '{}', '[1]', '[{"path":"/"}]']) {
        write('a.json', '{"dox":{"describe":1},"routes":$routes}');
        await fails('has no routes to compare');
      }
      File('a.json').writeAsBytesSync(<int>[0xff, 0xfe, 0xff]);
      await fails('Could not check the app');
    });

    test('an app that does not load', () async {
      write('a.json', jsonEncode(file(text)));
      expect(await run(null), isEmpty);
      expect(exitCode, 1);
    });

    test('generated files of old code: an error, whatever their age', () async {
      write('a.json', jsonEncode(file(text)));
      write('pubspec.yaml', '''
name: blog
environment: {sdk: ^3.13.0}
dev_dependencies:
  build_runner: {path: fake}
''');
      // like the real one: `--only-check` fails when a file is not right
      write('fake/pubspec.yaml', '''
name: build_runner
environment: {sdk: ^3.13.0}
''');
      write('fake/bin/build_runner.dart', '''
import 'dart:io';
void main(List<String> args) {
  print('E the real error');
  bool right = args.join(' ') == 'build --only-check';
  exit(right && !File('old').existsSync() ? 0 : 1);
}
''');
      write('old', '');
      expect(await run(loaded(text)), isEmpty);
      expect(err.toString(), contains('Checking the generated files...'));
      expect(err.toString(), contains('E the real error'));
      expect(err.toString(), contains('The build check failed, see above.'));
      expect(exitCode, 1);
      exitCode = 0;
      // a watch runs: a check stops it, and it keeps the files new
      File lock = File('.dart_tool/build/lock/build_runner.lock')
        ..createSync(recursive: true);
      write('hold.dart', '''
import 'dart:io';
void main(List<String> args) {
  File(args[0]).openSync(mode: FileMode.append).lockSync(FileLock.exclusive);
  print('locked');
  stdin.readLineSync();
}
''');
      Process holder = await Process.start(
        Platform.resolvedExecutable,
        <String>['hold.dart', lock.path],
      );
      try {
        await holder.stdout.first;
        err.clear();
        expect(await run(loaded(text)), contains('No breaks'));
        expect(err.toString(), isEmpty);
      } finally {
        holder.kill();
        await holder.exitCode;
      }
      File('old').deleteSync();
      err.clear();
      expect(await run(loaded(text)), contains('No breaks'));
      expect(err.toString(), isNot(contains('E the real error')));
      expect(exitCode, 0);
    });

    test('a file from before the build has no shapes: an error', () async {
      Json blind = file(text);
      (blind['routes'] as List<Json>).single.remove('response');
      write('a.json', jsonEncode(blind));
      expect(await run(loaded(text)), isEmpty);
      expect(err.toString(), contains('write the file again'));
      expect(exitCode, 1);
      exitCode = 0;
      // an app that has no shapes
      expect(await run(loaded()), contains('No breaks'));
      // only a new route has one
      (blind['routes'] as List<Json>).single['path'] = '/b';
      write('a.json', jsonEncode(blind));
      expect(
        await run(loaded(text)),
        contains('GET /b: the route was removed'),
      );
    });

    test('something is not compared: the last line says so', () async {
      write('a.json', jsonEncode(file(text)));
      String out = await run(loaded());
      expect(out, contains('Not compared'));
      expect(out, contains('No breaks found in the parts that were compared.'));
      expect(out, isNot(contains('the app still does')));
      expect(exitCode, 0);
    });

    test('no build: an error, because there are no shapes', () async {
      write('a.json', jsonEncode(file(text)));
      File('lib/generated/openapi.g.dart').deleteSync();
      expect(await run(loaded()), isEmpty);
      expect(err.toString(), contains('dox build_runner:build'));
      expect(exitCode, 1);
    });
  });
}
