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
        _model('x: int|min:5|max:1'): 'min is more than max',
        _model('x: string|max:300'): 'Use text',
        _model('x: string|in:a,b|default:c'): 'can not be the default',
        _model('id: int'): 'already has this field',
        _model('class: int'): 'already uses this name',
        _model('userName: int'): 'snake_case',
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

    test('text from the spec can not leave its string', () {
      expect(FeatureWriter.quote(r"a'b$c\"), r"'a\'b\$c\\'");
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
