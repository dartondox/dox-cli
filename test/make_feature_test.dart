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

    test('writes the files, and a second run changes nothing', () async {
      await run(<String>['spec.yaml']);
      expect(exitCode, 0);
      File model = File('lib/app/models/order/order.model.dart');
      model.writeAsStringSync('// mine');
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
