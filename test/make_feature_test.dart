import 'dart:async';
import 'dart:io';

import 'package:dox/src/feature/feature_generator.dart';
import 'package:dox/src/feature/feature_spec.dart';
import 'package:dox/src/feature/feature_writer.dart';
import 'package:test/test.dart';

const String _spec = '''
models:
  order_item:
    fields:
      sku: string|max:20
    belongs_to: [order]
    routes: [index, store]
  order:
    fields:
      reference: string|max:50|unique
      status: string|in:draft,paid|default:draft
      secret: string|nullable|hidden
    has_many: [order_item]
''';

/// a model `a` with one [field], and more [lines]
String _model(String field, [String lines = '']) {
  return 'models:\n  a:\n    fields:\n      $field\n$lines';
}

void main() {
  Matcher fails(String part) {
    return throwsA(
      isA<SpecException>().having(
        (SpecException e) => e.message,
        'message',
        contains(part),
      ),
    );
  }

  group('spec', () {
    test('puts a parent before its children', () {
      expect(
        FeatureSpec.parse(_spec).models.map((ModelSpec m) => m.table),
        <String>['orders', 'order_items'],
      );
    });

    test('tells what is wrong', () {
      Map<String, String> bad = <String, String>{
        'models: [': 'not valid YAML',
        'model:\n  a: 1': 'unknown key "model"',
        _model('x: strng'): '"strng" is not a type',
        _model('x: int|email'): '"email" is not a rule for int',
        _model('x: int|min:a'): '"a" is not a number',
        _model('x: int|min:5|max:1'): 'min 5 is more than max 1',
        _model('x: string|max:300'): 'Use text',
        _model('x: string|in:a,b|default:c'): 'can not be the default',
        _model('id: int'): 'already has this field',
        _model('class: int'): 'already has class',
        _model('userName: int'): 'snake_case',
        _model('address_1: int'): 'like address1',
        _model('first: string'): 'already has first',
        _model('to_string: string'): 'already has toString',
        _model('schema: string'): 'already has schema',
        _model('int: string'): 'already has int',
        _model('x: string|unique|default:a'): 'default can not be',
        _model('x: string|max:3|default:long'): 'can not be the default',
        _model('x: string|email|default:a'): 'can not be the default',
        _model('x: int|max:5|default:6'): 'can not be the default',
        _model('x: int|max:3000000000'): 'Use bigint',
        _model('x: string|min:300'): 'min 300 is more than max 255',
        _model('x: string|min:-1'): 'more than 0',
        _model('x: string|email|max:5'): 'max must be 16',
        _model('x: string|uuid|max:20'): 'max must be 36',
        _model('x: string|email|url'): 'only one of',
        _model('x: string|in:a,b|max:5'): 'can not have min or max',
        _model('x: string|in:a,b|unique'): 'can not be unique',
        _model('x: bool|unique'): 'can not be unique',
        _model('x: int', '    routes:\n'): 'For no routes, write []',
        for (String name in <String>['image', 'session', 'list', 'case', 'req'])
          'models:\n  $name:\n    fields:\n      x: int\n':
              '$name: Dart or Dox already uses this name',
        'models:\n  order_item:\n    fields:\n      x: int\n'
                '  OrderItem:\n    fields:\n      x: int\n':
            'order_item two times',
        _model('x: int', '    belongs_to: [b]\n'): 'no model b',
        _model('x: int', '    has_many: [b]\n'): 'add the model b',
        _model('x: int', '    routes: [list]\n'): 'not a route',
        _model('x: int', '    auth: maybe\n'): 'true or false',
        '${_model('x: int', '    belongs_to: [b]\n')}'
                '  b:\n    fields:\n      y: int\n    belongs_to: [a]\n':
            'circle',
      };
      for (MapEntry<String, String> item in bad.entries) {
        expect(
          () => FeatureSpec.parse(item.key),
          fails(item.value),
          reason: item.key,
        );
      }
    });

    test('accepts words of Dart that can be a name', () {
      for (String name in <String>[
        'type', 'required', 'part', 'show', 'hide', 'on', 'of', 'library', //
        'static', 'operator', 'late', 'import', 'export', 'await', 'function',
      ]) {
        expect(
          FeatureSpec.parse(_model('$name: string')).models,
          hasLength(1),
          reason: name,
        );
      }
      expect(
        () =>
            FeatureSpec.parse('models:\n  await:\n    fields:\n      x: int\n'),
        fails('already uses'),
      );
    });

    test('uses the table of a model that the app has', () {
      FeatureSpec spec = FeatureSpec.parse(
        'models:\n  person:\n    fields:\n      x: int|unique\n'
        '  pet:\n    fields:\n      x: int\n    belongs_to: [person]\n',
        existing: <String, String>{'person': 'people'},
      );
      String dtos = <String>[
        for (ModelSpec model in spec.models)
          ...const FeatureWriter('app').files(model).values,
      ].join();
      expect(dtos, contains("@Unique('people'"));
      expect(dtos, contains("@Exists('people')"));
      expect(dtos, isNot(contains('persons')));
    });

    test('a key name must fit in the database', () {
      String long = 'customer_subscription_plan_history_entry';
      expect(
        () => FeatureSpec.parse(
          _model('x: int', '    belongs_to: [$long]\n'),
          existing: <String, String>{long: 'x'},
        ).models.single.name,
        returnsNormally,
      );
      expect(
        () => FeatureSpec.parse(_model('${long}_of_the_company: int|unique')),
        fails('more than 63'),
      );
    });

    test('a number can have limits below zero', () {
      FeatureSpec spec = FeatureSpec.parse(_model('x: int|min:-9|max:-2'));
      expect(spec.models.single.fields.single.max, -2);
    });

    test('a parent can be a model of the app', () {
      FeatureSpec spec = FeatureSpec.parse(
        _model('x: int', '    belongs_to: [user|nullable]\n'),
        existing: <String, String>{'user': 'people'},
      );
      expect(
        const FeatureWriter('app').migration(spec.models.single),
        contains(
          "table.foreignId('user_id').nullable()"
          ".constrained('people').nullOnDelete();",
        ),
      );
    });
  });

  group('code', () {
    const FeatureWriter writer = FeatureWriter('app');
    ModelSpec order = FeatureSpec.parse(_spec).models.first;
    Map<String, String> files = writer.files(order);

    test('puts the rules in the DTO, the columns in the migration', () {
      String dto = files['lib/app/dtos/save_order/save_order.dto.dart']!;
      expect(dto, contains("@Unique('orders', ignoreParam: 'id')"));
      expect(dto, contains("@In(<Object>['draft', 'paid'])"));
      expect(dto, contains("this.status = 'draft'"));
      expect(
        writer.migration(order),
        contains("table.string('reference', 50).unique();"),
      );
    });

    test('an update keeps a hidden field that is not in the body', () {
      Map<String, String> files = writer.files(
        FeatureSpec.parse(
          _model('n: int|default:3|hidden\n      m: int|default:4'),
        ).models.single,
      );
      expect(
        files['lib/app/http/controllers/a.controller.dart'],
        allOf(contains('a.n = body.n ?? a.n ?? 3;'), contains('a.m = body.m;')),
      );
      expect(
        files['lib/app/dtos/save_a/save_a.dto.dart'],
        allOf(contains('final int? n;'), contains('this.m = 4')),
      );
    });

    test('a text with no limit fits in MySQL', () {
      ModelSpec model(String field) {
        return FeatureSpec.parse(_model(field)).models.single;
      }

      expect(writer.migration(model('x: text')), contains("longText('x')"));
      expect(writer.migration(model('x: text|max:99')), contains("text('x')"));
    });

    test('the test changes a field, and makes no row it can not', () {
      String test(String field) {
        return writer.files(
          FeatureSpec.parse(_model(field)).models.single,
        )['test/a_test.dart']!;
      }

      expect(test('x: string'), contains("{...body, 'x': 'b'}"));
      expect(test('x: int|max:1'), isNot(contains('...body')));
      expect(test('x: int|min:1|max:20|unique'), isNot(contains('body: body')));
      expect(
        test('x: string|max:3|unique'),
        contains("'x': stamp.substring(7)"),
      );
      expect(test('x: string'), isNot(contains('String stamp')));
    });

    test('hides a hidden field', () {
      expect(
        files['lib/app/models/order/order.model.dart'],
        contains("get hidden => <String>['secret'];"),
      );
    });

    test('does not delete a parent that has children', () {
      expect(
        files['lib/app/http/controllers/order.controller.dart'],
        contains("OrderItem().where('order_id', order.id).count() > 0"),
      );
    });

    test('looks for each child that stops the delete', () {
      FeatureSpec spec = FeatureSpec.parse('''
models:
  a:
    fields:
      x: int
  b:
    fields:
      x: int
    belongs_to: [a|cascade]
  c:
    fields:
      x: int
    belongs_to: [b, a|nullable]
''');
      String controller = writer.files(
        spec.models.first,
      )['lib/app/http/controllers/a.controller.dart']!;
      expect(
        controller,
        contains(
          "C().whereIn('b_id', B().where('a_id', a.id).select('id')).count()",
        ),
      );
      expect('409'.allMatches(controller), hasLength(1));
    });

    test('text from the spec can not leave its string', () {
      expect(FeatureWriter.quote(r"a'b$c\"), r"'a\'b\$c\\'");
      expect(FeatureWriter.quote('a\nb'), r"'a\nb'");
    });

    test('writes only the routes of the spec', () {
      String router = writer.files(
        FeatureSpec.parse(_spec).models.last,
      )['lib/routes/order_item.dart']!;
      expect(router, contains("get prefix => 'api/order-items'"));
      expect('Route.'.allMatches(router), hasLength(2));
    });
  });

  group('command', () {
    late Directory folder;
    late Directory before;

    setUp(() {
      before = Directory.current;
      folder = Directory.systemTemp.createTempSync('dox_generate_');
      Directory.current = folder;
      File('pubspec.yaml').writeAsStringSync(
        'name: app\ndependencies:\n  dox_orm: any\n  dox_migration: any\n',
      );
      File('lib/config/app.dart').createSync(recursive: true);
      File('spec.yaml').writeAsStringSync(_spec);
    });

    tearDown(() {
      exitCode = 0;
      Directory.current = before;
      folder.deleteSync(recursive: true);
    });

    Future<String> run(List<String> args) async {
      StringBuffer out = StringBuffer();
      await runZoned(
        () => FeatureGenerator().run(args),
        zoneSpecification: ZoneSpecification(
          print: (Zone self, ZoneDelegate parent, Zone zone, String line) {
            out.writeln(line);
          },
        ),
      );
      return '$out';
    }

    /// path => text, of every file in the app
    Map<String, String> snapshot() {
      return <String, String>{
        for (FileSystemEntity e in Directory('.').listSync(recursive: true))
          if (e is File) e.path: e.readAsStringSync(),
      };
    }

    test('--dry-run lists the files and writes nothing', () async {
      Map<String, String> old = snapshot();
      String out = await run(<String>['spec.yaml', '--dry-run']);
      expect(out, contains('create  lib/app/models/order/order.model.dart'));
      expect(out, contains('create  db/migration/migrations.dart'));
      expect(snapshot(), old);
    });

    test('ends with the steps to run, with the migration', () async {
      String out = await run(<String>['spec.yaml']);
      expect(
        out,
        contains(
          'Run `dox build_runner:build`, then `dox migrate`, then `dart test`.',
        ),
      );
    });

    test('under a watch it does not say to wait for the build end', () async {
      File lock = File('.dart_tool/build/lock/build_runner.lock')
        ..createSync(recursive: true);
      File('hold.dart').writeAsStringSync(
        "import 'dart:io';\n"
        'void main(List<String> args) {\n'
        '  File(args[0]).openSync(mode: FileMode.append)'
        '.lockSync(FileLock.exclusive);\n'
        "  print('locked');\n"
        '  stdin.readLineSync();\n'
        '}\n',
      );
      Process holder = await Process.start(
        Platform.resolvedExecutable,
        <String>['hold.dart', lock.path],
      );
      addTearDown(holder.kill);
      await holder.stdout.first;
      String out = await run(<String>['spec.yaml']);
      expect(
        out,
        contains(
          'When the generated files are there, run `dox migrate`, then '
          '`dart test`.',
        ),
      );
    });

    test('writes the files, and a second run changes nothing', () async {
      await run(<String>['spec.yaml']);
      expect(exitCode, 0);
      File model = File('lib/app/models/order/order.model.dart');
      model.writeAsStringSync('// mine', mode: FileMode.append);
      expect(
        File('db/migration/migrations.dart').readAsStringSync(),
        allOf(
          contains('CreateOrdersTable()'),
          contains('CreateOrderItemsTable()'),
        ),
      );
      Map<String, String> old = snapshot();
      expect(await run(<String>['spec.yaml']), contains('Nothing to do'));
      expect(snapshot(), old);
    });

    test('stops when an old file does not match the spec', () async {
      await run(<String>['spec.yaml']);
      File('lib/routes/order.dart').deleteSync();
      File('spec.yaml').writeAsStringSync(
        _spec.replaceFirst('      secret:', '      total: int\n      secret:'),
      );
      Map<String, String> old = snapshot();
      expect(await run(<String>['spec.yaml']), contains('has no total'));
      expect(exitCode, 1);
      expect(snapshot(), old);
      File('lib/app/models/order/order.model.dart').deleteSync();
      expect(await run(<String>['spec.yaml']), contains('model order is not'));
    });

    test('open routes do not show a model that needs a user', () {
      FeatureSpec spec = FeatureSpec.parse(
        '${_model('x: int', '    has_many: [b, c]\n')}'
        '  b:\n    fields:\n      x: int\n    belongs_to: [a]\n'
        '    auth: true\n    has_many: [d]\n'
        '  c:\n    fields:\n      x: int\n    belongs_to: [a]\n'
        '  d:\n    fields:\n      x: int\n    belongs_to: [b]\n',
      );
      Map<String, String> code = <String, String>{
        for (ModelSpec model in spec.models)
          model.name: const FeatureWriter('app').files(
            model,
          )['lib/app/http/controllers/${model.name}.controller.dart']!,
      };
      expect(code['a'], contains(".preload('cs')"));
      expect(code['a'], isNot(contains(".preload('bs')")));
      expect(code['b'], contains(".preload('a').preload('ds')"));
      expect(code['d'], isNot(contains('preload')));
    });

    test('says what an old child needs for a new parent', () async {
      File('spec.yaml').writeAsStringSync(_model('x: int'));
      await run(<String>['spec.yaml']);
      File('spec.yaml').writeAsStringSync(
        '${_model('x: int', '    belongs_to: [b|nullable]\n')}'
        '  b:\n    fields:\n      x: int\n    has_many: [a]\n',
      );
      String out = await run(<String>['spec.yaml']);
      expect(exitCode, 0);
      expect(out, contains('int? bId;'));
      expect(out, contains('B? b;'));
      expect(out, contains("table.foreignId('b_id').nullable()"));
      // `/api/bs/{id}` loads the rows of a by the new column
      expect(out, contains('Until then, the tests of b fail'));
      expect(out, isNot(contains('to each a')));
    });

    test('says what an old child needs for a new required parent', () async {
      const String b = '  b:\n    fields:\n      x: int\n';
      File('spec.yaml').writeAsStringSync(_model('x: int'));
      await run(<String>['spec.yaml']);
      File('spec.yaml')
          .writeAsStringSync('${_model('x: int', '    belongs_to: [b]\n')}$b');
      String out = await run(<String>['spec.yaml']);
      expect(out, contains('and bId to the DTO and the controller'));
      expect(out, contains('Add b_id to each a that a test makes'));
      expect(out, contains('Until then, the tests of b fail'));

      // a model with no routes, and a parent that is only in the app
      File('lib/app/http/controllers/a.controller.dart').deleteSync();
      File('spec.yaml').writeAsStringSync(
        _model('x: int', '    routes: []\n    belongs_to: [b]\n'),
      );
      out = await run(<String>['spec.yaml']);
      expect(out, contains('and bId to the DTO'));
      File('lib/app/dtos/save_a/save_a.dto.dart').deleteSync();
      File('spec.yaml').writeAsStringSync(
        _model('x: int\n      y: int', '    routes: []\n    belongs_to: [b]\n'),
      );
      out = await run(<String>['spec.yaml']);
      expect(out, contains('Add this to lib/app/models/a/a.model.dart:'));
      expect(out, contains('has no y. Add it there, and make a migration'));
      expect(out, isNot(contains('Until then')));
    });

    test(
      'says that the tests of a new parent fail only when they do',
      () async {
        Future<String> add(String b, [String options = '']) async {
          for (String path in <String>['lib', 'db', 'test']) {
            if (Directory(path).existsSync()) {
              Directory(path).deleteSync(recursive: true);
            }
          }
          for (String name in <String>['app', 'auth']) {
            File('lib/config/$name.dart')
              ..createSync(recursive: true)
              ..writeAsStringSync('var a = AuthConfig();');
          }
          const String c =
              '  c:\n    fields:\n      x: int\n    belongs_to: [a]\n';
          File('spec.yaml').writeAsStringSync('${_model('x: int')}$c');
          await run(<String>['spec.yaml']);
          File('spec.yaml').writeAsStringSync(
            '${_model('x: int', '    belongs_to: [b$options]\n')}$c'
            '  b:\n    fields:\n      x: int\n$b',
          );
          return run(<String>['spec.yaml']);
        }

        File('pubspec.yaml')
            .writeAsStringSync('  dox_auth: any\n', mode: FileMode.append);
        const String fails = 'Until then, the tests of b fail';
        expect(await add(''), contains(fails));
        // the delete of b also removes a, which can have a c
        expect(await add('', '|cascade'), contains(fails));
        expect(await add('', '|nullable'), isNot(contains(fails)));
        expect(
          await add(
            '  d:\n    fields:\n      x: int\n    belongs_to: [b]\n',
            '|nullable',
          ),
          isNot(contains(fails)),
        );
        // the tests of e and b: a delete of e also removes b
        const String e = '    belongs_to: [e|cascade]\n';
        expect(
          await add('$e  e:\n    fields:\n      x: int\n'),
          contains('the tests of e and b fail'),
        );
        // a test that can not make its rows
        File('lib/app/models/u/u.model.dart')
          ..createSync(recursive: true)
          ..writeAsStringSync('class U extends UGenerator {}');
        expect(await add('    belongs_to: [u]\n'), isNot(contains(fails)));
        expect(await add('    auth: true\n'), isNot(contains(fails)));
        expect(await add('    routes: [index]\n'), isNot(contains(fails)));
      },
    );

    test('an old parent needs a check for an old child', () async {
      const String more = '  b:\n    fields:\n      x: int\n';
      const String c = '  c:\n    fields:\n      x: int\n    belongs_to: [b]\n';
      File('spec.yaml').writeAsStringSync('${_model('x: int')}$more$c');
      await run(<String>['spec.yaml']);
      File('spec.yaml').writeAsStringSync(
        '${_model('x: int', '    belongs_to: [b, c]\n')}$more$c',
      );
      String out = await run(<String>['spec.yaml']);
      expect(out, contains("await A().where('b_id', b.id).count() > 0"));
      expect(out, contains("await A().where('c_id', c.id).count() > 0"));
      expect(out, isNot(contains('Until then')));

      // the check of another child with a similar name is not this check
      File controller = File('lib/app/http/controllers/b.controller.dart');
      String code = controller.readAsStringSync();
      controller.writeAsStringSync(
        "/* await BA().where('b_id', b.id).count() */$code",
      );
      out = await run(<String>['spec.yaml']);
      expect(out, contains("await A().where('b_id', b.id).count() > 0"));

      // with the check in the controller there is no note for it
      controller.writeAsStringSync(
        "/* await A().where(\n'b_id', b.id,\n).count() */\n"
        '${controller.readAsStringSync()}',
      );
      out = await run(<String>['spec.yaml']);
      expect(out, contains("A().where('c_id', c.id)"));
      expect(out, isNot(contains("A().where('b_id', b.id)")));
    });

    test('says what a parent that is not in the spec needs', () async {
      File('spec.yaml').writeAsStringSync(_model('x: int'));
      await run(<String>['spec.yaml']);
      File('b.yaml').writeAsStringSync(
        'models:\n  b:\n    fields:\n      x: int\n    belongs_to: [a]\n',
      );
      expect(
        await run(<String>['b.yaml']),
        allOf(
          contains("await B().where('a_id', a.id).count() > 0"),
          contains("import 'package:app/app/models/b/b.model.dart';"),
        ),
      );
    });

    test('an old model: later migrations, other keys, passwords', () async {
      File model = File('lib/app/models/a/a.model.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          "@DoxModel(table: 'as')\nclass A {\n@Column()\nint? x;\n"
          '@Column()\nString? password;\n}',
        );
      File('db/migration/2026_01_01_000000_create_as_table.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync("schema.create('as')");
      File('spec.yaml')
          .writeAsStringSync(_model('x: int\n      password: string|hidden'));
      expect(await run(<String>['spec.yaml']), contains('as plain text'));
      expect(exitCode, 0);
      // no migration has the table: do not make it a second time
      File('db/migration/2026_01_01_000000_create_as_table.dart').deleteSync();
      expect(await run(<String>['spec.yaml']), contains('No migration for'));
      expect(
        Directory('db/migration')
            .listSync()
            .map((FileSystemEntity e) => e.path),
        isNot(contains(endsWith('create_as_table.dart'))),
      );
      File('spec.yaml').writeAsStringSync(
        _model(
          'x: int\n      password: string|hidden\n      y: int',
          '    routes: [index]\n',
        ),
      );
      expect(await run(<String>['spec.yaml']), contains('has no y'));
      model.writeAsStringSync("@DoxModel(table: 'as', primaryKey: 'uid')");
      expect(await run(<String>['spec.yaml']), contains('primary key of a'));
      expect(exitCode, 1);
    });

    test('says that old routes are open after auth: true', () async {
      String spec(String a, String b) =>
          '${_model('x: int', '    has_many: [b]\n$a')}'
          '  b:\n    fields:\n      x: int\n    belongs_to: [a]\n$b';
      const String auth = '    auth: true\n';
      File('pubspec.yaml')
          .writeAsStringSync('  dox_auth: any\n', mode: FileMode.append);
      File('lib/config/auth.dart').writeAsStringSync('var a = AuthConfig();');
      File('spec.yaml').writeAsStringSync(spec('', ''));
      await run(<String>['spec.yaml']);
      File('spec.yaml').writeAsStringSync(spec('', auth));
      expect(
        await run(<String>['spec.yaml']),
        allOf(
          contains('/api/bs is still open to everyone'),
          contains('<dynamic>[AuthMiddleware()]'),
          contains("Remove .preload('bs')"),
          contains('Then delete test/b_test.dart'),
        ),
      );
      // both sides show the other one
      File('spec.yaml').writeAsStringSync(spec(auth, ''));
      expect(
        await run(<String>['spec.yaml']),
        contains("Remove .preload('a')"),
      );
      File route = File('lib/routes/b.dart');
      String old = route.readAsStringSync();
      route.writeAsStringSync('$old// middleware: Guard()');
      File('spec.yaml').writeAsStringSync(spec('', auth));
      expect(
        await run(<String>['spec.yaml']),
        allOf(contains('has middleware, but'), isNot(contains('still open'))),
      );
      route.writeAsStringSync(old);
      File('spec.yaml').writeAsStringSync(spec(auth, auth));
      String out = await run(<String>['spec.yaml']);
      expect(out, contains('/api/as is still open to everyone'));
      expect(out, isNot(contains('Remove .preload')));
      for (String name in <String>['a', 'b']) {
        File('lib/routes/$name.dart').deleteSync();
      }
      await run(<String>['spec.yaml']);
      expect(await run(<String>['spec.yaml']), isNot(contains('still open')));
    });

    test('a primary key that is an int is fine', () async {
      File('lib/app/models/b/b.model.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync("@DoxModel(table: 'bs', primaryKeyType: int)");
      File('spec.yaml')
          .writeAsStringSync(_model('x: int', '    belongs_to: [b]\n'));
      await run(<String>['spec.yaml']);
      expect(exitCode, 0);
      expect(File('lib/routes/a.dart').existsSync(), isTrue);
    });

    test('a parent in the app above an old model gets its check', () async {
      File('spec.yaml').writeAsStringSync(
        '${_model('x: int')}'
        '  b:\n    fields:\n      x: int\n    belongs_to: [a|cascade]\n',
      );
      await run(<String>['spec.yaml']);
      File('spec.yaml').writeAsStringSync(
        'models:\n  b:\n    fields:\n      x: int\n'
        '    belongs_to: [a|cascade]\n'
        '  c:\n    fields:\n      x: int\n    belongs_to: [b]\n',
      );
      expect(
        await run(<String>['spec.yaml']),
        contains(
          "C().whereIn('b_id', B().where('a_id', a.id).select('id')).count()",
        ),
      );
    });

    test('says which route an old router does not have', () async {
      File('spec.yaml')
          .writeAsStringSync(_model('x: int', '    routes: [index, store]\n'));
      await run(<String>['spec.yaml']);
      File('spec.yaml').writeAsStringSync(_model('x: int'));
      expect(await run(<String>['spec.yaml']), contains('route for destroy'));
    });

    test('the update test reads the row, with a value that is new', () {
      String test(String field) {
        return const FeatureWriter('app').files(
          FeatureSpec.parse(_model(field)).models.single,
        )['test/a_test.dart']!;
      }

      expect(test('x: string'), contains("expect(saved?.x, 'b')"));
      expect(test('x: bool|default:false'), contains('expect(saved?.x, true)'));
      expect(test('x: bool|default:true'), contains('expect(saved?.x, false)'));
      expect(test('x: int|default:2'), contains('expect(saved?.x, 1)'));
      expect(
        test('x: string|in:c,d|default:d'),
        contains("expect(saved?.x, 'c')"),
      );
    });

    test('says what an old parent needs for a new child', () async {
      File('spec.yaml').writeAsStringSync(_model('x: int'));
      await run(<String>['spec.yaml']);
      File('spec.yaml').writeAsStringSync(
        '${_model('x: int', '    has_many: [b]\n')}'
        '  b:\n    fields:\n      password: string\n    belongs_to: [a]\n',
      );
      String out = await run(<String>['spec.yaml']);
      expect(exitCode, 0);
      expect(out, contains('List<B> bs = <B>[];'));
      expect(out, contains("B().where('a_id', a.id).count() > 0"));
      expect(out, contains('b.password is saved as plain text'));
      expect(await run(<String>['spec.yaml']), contains('List<B> bs'));
    });

    test(
      'stops when an old parent has a column that the spec has not',
      () async {
        File('spec.yaml').writeAsStringSync(_model('x: int'));
        await run(<String>['spec.yaml']);
        File model = File('lib/app/models/a/a.model.dart');
        model.writeAsStringSync(
          model.readAsStringSync().replaceFirst(
            '@Column()',
            "@Column(name: 'y')\n  String? why;\n\n  @Column()",
          ),
        );
        expect(await run(<String>['spec.yaml']), contains('Nothing to do'));
        File('spec.yaml').writeAsStringSync(
          '${_model('x: int')}'
          '  b:\n    fields:\n      y: int\n    belongs_to: [a]\n',
        );
        expect(
          await run(<String>['spec.yaml']),
          contains('has the column why'),
        );
        expect(File('lib/routes/b.dart').existsSync(), isFalse);
      },
    );

    test('a spec that is not UTF-8 is an error with no stack', () async {
      File('spec.yaml').writeAsBytesSync(<int>[0xff, 0xfe, 0x41]);
      expect(await run(<String>['spec.yaml']), contains('Could not read'));
      expect(exitCode, 1);
    });

    test('stops when the app has the table', () async {
      File('spec.yaml')
          .writeAsStringSync('models:\n  job:\n    fields:\n      x: int\n');
      expect(
        await run(<String>['spec.yaml', '--dry-run']),
        contains('create  lib/app/models/job/job.model.dart'),
      );
      File('pubspec.yaml')
          .writeAsStringSync('  dox_queue: any\n', mode: FileMode.append);
      expect(await run(<String>['spec.yaml']), contains('dox_queue already'));
      File('spec.yaml').writeAsStringSync(_model('x: int'));
      File('db/migration/2026_01_01_000000_start.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync("schema.create('as', (Table table) {});");
      expect(await run(<String>['spec.yaml']), contains('makes the table as'));
      expect(Directory('lib/app').existsSync(), isFalse);
    });

    test('auth needs dox_auth and its config', () async {
      File('spec.yaml').writeAsStringSync(_model('x: int', '    auth: true\n'));
      expect(await run(<String>['spec.yaml']), contains('dox add auth'));
      File('pubspec.yaml')
          .writeAsStringSync('  dox_auth: any\n', mode: FileMode.append);
      expect(await run(<String>['spec.yaml']), contains('dox auth:install'));
      expect(exitCode, 1);
      expect(Directory('db').existsSync(), isFalse);
      File('lib/config/auth.dart').writeAsStringSync('var a = AuthConfig();');
      exitCode = 0;
      await run(<String>['spec.yaml']);
      expect(exitCode, 0);
      expect(
        File('lib/routes/a.dart').readAsStringSync(),
        contains('AuthMiddleware()'),
      );
    });
  });
}
