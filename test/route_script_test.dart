import 'dart:io';

import 'package:dox/src/tools/route_list.dart';
import 'package:test/test.dart';

/// a small copy of dox_core: only what the route script uses
const String _core = r'''
class ControllerAction {
  Object get controller => '';
}

class Folder {
  final List<String> prefix = <String>[];
  final String? domain = null;
  late final String root = '$appFolder/public';
}

String appFolder = '';

class Config {
  final List<Object> globalMiddleware = <Object>[];
  final OpenApiConfig openApi = OpenApiConfig();
}

class Registry {
  final List<Object> operations = <Object>[];
  final Map<String, Object> schemas = <String, Object>{};
}

class OpenApiConfig {
  OpenApiConfig({this.securityByMiddleware, Registry? registry})
    : registry = registry ?? Registry();

  final Object? securityByMiddleware;
  final Registry registry;
}

class RouteData {
  String method = 'GET';
  String path = '/api/users/{id}';
  String? domain;
  String? name;
  Object? controllers = <Object>[];
  Object? action;
  bool isWebSocket = false;
  List<String> paramNames = <String>['id'];
}

class AppRoutes {
  final List<RouteData> routes = <RouteData>[RouteData()];
  final List<RouteData> fallbacks = <RouteData>[];
  final Map<String, Function> mounts = <String, Function>{};
  final Set<String> mountsWithMiddleware = <String>{};
  final List<Folder> statics = <Folder>[Folder()];
}

class Dox {
  Config config = Config();
  void initialize(Object app) {}
  AppRoutes loadRoutes() => AppRoutes();
}

class PathConverter {
  static bool isSupportedMethod(String method) => true;
}

class ResponseDoc {
  Object? schema;
}

class RouteDoc {
  Object? body;
  Object? query;
  String operationId = 'UserController.show';
  Map<int, ResponseDoc> responses = <int, ResponseDoc>{};
  Map<String, Object> params = <String, Object>{
    'id': <String, Object>{'type': 'integer'},
  };
}

class SchemaResolver {
  const SchemaResolver();
  Object? resolve(Object? schema) => schema;
}

class OpenApiRouteReader {
  OpenApiRouteReader(this.config);
  final OpenApiConfig config;
  RouteDoc? read(RouteData route) => RouteDoc();
}
''';

/// runs the real route script on a stub of dox_core
void main() {
  late Directory app;
  late Directory before;

  void write(String file, String text) {
    File('${app.path}/$file')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
  }

  setUp(() async {
    before = Directory.current;
    app = Directory.systemTemp.createTempSync('dox_script_');
    write(
      'pubspec.yaml',
      'name: app\nenvironment:\n  sdk: ^3.10.0\n'
          'dependencies:\n'
          '  dox_core:\n    path: core\n'
          '  dox_openapi:\n    path: openapi\n',
    );
    write(
      'core/pubspec.yaml',
      'name: dox_core\nenvironment:\n  sdk: ^3.10.0\n',
    );
    write(
      'openapi/pubspec.yaml',
      'name: dox_openapi\nenvironment:\n  sdk: ^3.10.0\n',
    );
    write('core/lib/dox_core.dart', _core);
    write(
      'core/lib/router/route_data.dart',
      "export '../dox_core.dart' show RouteData;\n",
    );
    write(
      'core/lib/openapi/openapi_route_reader.dart',
      "export '../dox_core.dart' show OpenApiRouteReader;\n",
    );
    write(
      'openapi/lib/dox_openapi.dart',
      "export 'package:dox_core/dox_core.dart'\n"
          '    show PathConverter, RouteDoc, ResponseDoc, SchemaResolver;\n',
    );
    write(
      'lib/config/app.dart',
      "import 'dart:io';\nimport 'package:dox_core/dox_core.dart';\n"
          'String _folder() => appFolder = Directory.current.path;\n'
          'final String appConfig = _folder();\n',
    );
    ProcessResult get = await Process.run(Platform.resolvedExecutable, <String>[
      'pub',
      'get',
      '--offline',
    ], workingDirectory: app.path);
    expect(get.exitCode, 0, reason: '${get.stdout}${get.stderr}');
    Directory.current = app;
  });

  tearDown(() {
    Directory.current = before;
    exitCode = 0;
    app.deleteSync(recursive: true);
  });

  test('the script gives the static folders and the path params', () async {
    StringBuffer err = StringBuffer();
    LoadedRoutes? loaded = await RouteList(err: err)
        .load('describe', docs: true);
    expect(loaded, isNotNull, reason: '$err');
    expect(loaded!.rows.first.shape['params'], <Object?>[
      <String, Object?>{
        'name': 'id',
        'schema': <String, Object?>{'type': 'integer'},
      },
    ]);
    expect(loaded.rows.last.toJson(), <String, Object?>{
      'method': 'STATIC',
      'path': '/',
      'name': null,
      'handler': 'public',
      'middleware': <String>[],
    });
  }, timeout: const Timeout(Duration(minutes: 3)));
}
