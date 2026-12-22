import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dox/src/command_registry.dart';
import 'package:dox/src/tools/describe.dart';
import 'package:dox/src/tools/route_list.dart';
import 'package:test/test.dart';

/// gives fixed routes, with no run of an app
class _FakeRoutes extends RouteList {
  _FakeRoutes(this.result);

  final LoadedRoutes? result;
  int calls = 0;

  @override
  Future<LoadedRoutes?> load(String command, {bool docs = false}) async {
    calls++;
    return result;
  }
}

/// one route as the script prints it
Map<String, dynamic> _route(
  String method,
  String action,
  String operation, [
  Map<String, dynamic> shape = const <String, dynamic>{},
]) {
  String fn = "Closure: (DoxRequest) => dynamic from Function '$action':.";
  return <String, dynamic>{
    'method': method,
    'path': '/posts',
    'name': null,
    'handler': fn,
    'controller': null,
    'action': fn,
    'websocket': false,
    'middleware': <dynamic>[],
    'operation': operation,
    ...shape,
  };
}

void main() {
  late Directory tempDir;
  late Directory originalCwd;
  late StringBuffer err;
  late _FakeRoutes routes;

  void write(String path, String text) {
    File(path)
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
  }

  /// run the command, give the JSON, or null when it printed nothing
  Future<Map<String, dynamic>?> run(List<String> args) async {
    StringBuffer out = StringBuffer();
    await runZoned(
      () => Describe(err: err, routes: routes).run(args),
      zoneSpecification: ZoneSpecification(
        print: (Zone self, ZoneDelegate parent, Zone zone, String line) {
          out.writeln(line);
        },
      ),
    );
    if (out.isEmpty) return null;
    return jsonDecode(out.toString()) as Map<String, dynamic>;
  }

  setUp(() {
    originalCwd = Directory.current;
    tempDir = Directory.systemTemp.createTempSync('dox_describe_test_');
    Directory.current = tempDir;
    err = StringBuffer();
    routes = _FakeRoutes(const LoadedRoutes(<RouteRow>[], <String, dynamic>{}));
    write('pubspec.yaml', 'name: blog\n');
    write('lib/config/app.dart', '');
    write('lib/post.controller.dart', '// class Fake {}\nclass PostC {}\n');
    write('lib/post.model.dart', '@DoxModel()\nclass Post {}\n');
    write(
      Describe.modelsFile,
      '{"describe":1,"models":[{"name":"Post"},{"name":"User"}]}',
    );
  });

  tearDown(() {
    exitCode = 0;
    Directory.current = originalCwd;
    tempDir.deleteSync(recursive: true);
  });

  test('describe is registered', () {
    expect(CommandRegistry.findCommand('describe'), isNotNull);
  });

  test('all parts, with the Dox packages and the migrations', () async {
    write('pubspec.lock', '''
packages:
  dox_core: {version: "3.3.0"}
  ioredis: {version: "1.0.0"}
  yaml: {version: "3.1.4"}
''');
    write('db/migration/2026_01_02_000000_b.dart', '');
    write('db/migration/2026_01_01_000000_a.sql', '');
    write('db/migration/migrations.dart', '');
    Map<String, dynamic> json = (await run(<String>[]))!;
    expect(json['dox']['app'], 'blog');
    expect(json['packages'], <Map<String, String>>[
      <String, String>{'name': 'dox_core', 'version': '3.3.0'},
      <String, String>{'name': 'ioredis', 'version': '1.0.0'},
    ]);
    expect(json['routes'], isEmpty);
    expect(json['models'], hasLength(2));
    expect(json['migrations'], <Map<String, String>>[
      <String, String>{'file': '2026_01_01_000000_a.sql', 'kind': 'sql'},
      <String, String>{'file': '2026_01_02_000000_b.dart', 'kind': 'dart'},
    ]);
    expect(exitCode, 0);
  });

  test('a route has its class, its file and its shapes', () async {
    routes = _FakeRoutes(
      LoadedRoutes.fromJson(<String, dynamic>{
        'routes': <dynamic>[
          _route('POST', 'store', 'PostC.store', <String, dynamic>{
            'request': <String, dynamic>{
              r'$ref': '#/components/schemas/SavePost',
            },
            'request_in': 'body',
          }),
          _route('PATCH', 'update', 'PostC.update_patch'),
          _route('GET', 'ping', 'getPing'),
        ],
        'schemas': <String, dynamic>{'SavePost': <String, dynamic>{}},
      }),
    );
    Map<String, dynamic> json = (await run(<String>['routes']))!;
    expect(json, isNot(contains('models')));
    List<dynamic> list = json['routes'] as List<dynamic>;
    expect(list[0]['handler'], 'PostC.store');
    expect(list[0]['file'], 'lib/post.controller.dart');
    expect(list[0]['request'], <String, String>{r'$ref': '#/schemas/SavePost'});
    expect(list[0]['request_in'], 'body');
    expect(list[1]['handler'], 'PostC.update');
    expect(list[2]['handler'], 'ping');
    expect(list[2], isNot(contains('file')));
    expect(json['schemas'], contains('SavePost'));
  });

  test('routes that do not load are null, the rest is there', () async {
    routes = _FakeRoutes(null);
    Map<String, dynamic> json = (await run(<String>[]))!;
    expect(json, contains('routes'));
    expect(json['routes'], isNull);
    expect(json['models'], hasLength(2));
  });

  test('--model gives one model and does not run the app', () async {
    Map<String, dynamic> json = (await run(<String>['--model=Post']))!;
    expect(json['models'], <Map<String, String>>[
      <String, String>{'name': 'Post'},
    ]);
    expect(routes.calls, 0);
    expect(await run(<String>['--model=Nope']), isNull);
    expect(err.toString(), contains('No model has the name Nope'));
    expect(exitCode, 1);
  });

  test('stale: a source file is newer than the last build', () async {
    DateTime now = DateTime.now();
    for (String path in <String>[
      'lib/config/app.dart',
      'lib/post.controller.dart',
      'lib/post.model.dart',
      Describe.modelsFile,
    ]) {
      File(path).setLastModifiedSync(now.subtract(const Duration(hours: 2)));
    }
    expect((await run(<String>['models']))!['dox']['stale'], isFalse);
    File('lib/post.model.dart')
        .setLastModifiedSync(now.subtract(const Duration(hours: 1)));
    Map<String, dynamic> json = (await run(<String>['models']))!;
    expect(json['dox']['stale'], isTrue);
    expect(json['dox']['hint'], contains('dox build_runner:build'));
    // a build that changes no generated file
    write('.dart_tool/build/asset_graph.json', '');
    expect((await run(<String>['models']))!['dox']['stale'], isFalse);
  });

  test('no models file is an error only when there are models', () async {
    File(Describe.modelsFile).deleteSync();
    // a build with an error deletes the file, but writes its graph
    write('.dart_tool/build/asset_graph.json', '');
    Map<String, dynamic> json = (await run(<String>['models']))!;
    expect(json['models'], isNull);
    expect(json['dox']['stale'], isTrue);
    expect(err.toString(), contains('dox_builder 3.3.0'));
    expect(exitCode, 1);
    exitCode = 0;
    err.clear();
    File('lib/post.model.dart').deleteSync();
    expect((await run(<String>['models']))!['models'], isEmpty);
    expect(err.toString(), isEmpty);
    expect(exitCode, 0);
  });

  test('stale: the file of a model is deleted', () async {
    write(
      Describe.modelsFile,
      '{"describe":1,"models":[{"name":"Old","file":"lib/old.dart"}]}',
    );
    expect((await run(<String>['models']))!['dox']['stale'], isTrue);
    write('lib/old.dart', '');
    write('.dart_tool/build/asset_graph.json', '');
    expect((await run(<String>['models']))!['dox']['stale'], isFalse);
  });

  test('--model gives each model with the name', () async {
    write(
      Describe.modelsFile,
      '{"describe":1,"models":[{"name":"Post","table":"a"},'
      '{"name":"Post","table":"b"}]}',
    );
    expect((await run(<String>['--model=Post']))!['models'], hasLength(2));
  });

  test('a file that is not text: no output, message on stderr', () async {
    File('lib/bad.dart').writeAsBytesSync(<int>[0xff, 0xfe, 0xff]);
    expect(await run(<String>['routes']), isNull);
    expect(err.toString(), contains('Could not describe the app'));
    expect(exitCode, 1);
  });

  test('a pub workspace has its lock file in a folder above', () async {
    write('pubspec.lock', 'packages:\n  dox_core: {version: "3.3.0"}\n');
    write('apps/api/pubspec.yaml', 'name: api\n');
    write('apps/api/lib/config/app.dart', '');
    Directory.current = Directory('apps/api');
    expect((await run(<String>['packages']))!['packages'], hasLength(1));
  });

  test('a models file that is not JSON: null, the rest is there', () async {
    write(Describe.modelsFile, '<<<<<<< HEAD');
    Map<String, dynamic> json = (await run(<String>[]))!;
    expect(json, contains('models'));
    expect(json['models'], isNull);
    expect(json['routes'], isEmpty);
    expect(json, contains('migrations'));
    expect(exitCode, 1);
  });

  test('missing models do not make the routes stale', () async {
    File(Describe.modelsFile).deleteSync();
    write('.dart_tool/build/asset_graph.json', '');
    expect((await run(<String>['routes']))!['dox']['stale'], isFalse);
    expect((await run(<String>['models']))!['dox']['stale'], isTrue);
  });

  test('wrong options and no app: exit code 1, no output', () async {
    expect(await run(<String>['tables']), isNull);
    expect(err.toString(), contains('Unknown option: tables'));
    expect(exitCode, 1);
    expect(await run(<String>['routes', '--model=Post']), isNull);
    expect(err.toString(), contains('--model works only with the models'));
    File('pubspec.yaml').deleteSync();
    expect(await run(<String>[]), isNull);
    expect(err.toString(), contains('No Dox app found here'));
  });

  test('only the docs script asks for the shapes', () {
    expect(RouteList.scriptSource('blog'), isNot(contains('OpenApiRoute')));
    String source = RouteList.scriptSource('blog', docs: true, registry: true);
    expect(source, contains("import 'package:blog/generated/openapi.g.dart'"));
    expect(source, contains('OpenApiRouteReader('));
    expect(
      RouteList.scriptSource('blog', docs: true),
      isNot(contains('generated.')),
    );
  });
}
