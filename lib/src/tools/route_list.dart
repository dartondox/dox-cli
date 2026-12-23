import 'dart:convert';
import 'dart:io';

import '../utils/run_script.dart';
import '../utils/utils.dart';
import 'live_reload.dart';

/// `dox route:list [--json]`: print every route of the app.
///
/// The CLI can not import the app, so it writes a small script into
/// `.dart_tool/dox/route_list.dart` and runs it with `dart run`. The
/// script calls `Dox().loadRoutes()` (dox_core), which registers the
/// routes of the app routers without a server and without providers.
/// It prints the routes as one JSON line after [RouteList.marker]. The
/// CLI reads that line and prints the table.
class RouteList {
  RouteList({StringSink? err}) : _err = err ?? stderr;

  /// error text goes here, not to stdout, so `--json` output stays clean
  final StringSink _err;

  /// the script prints the JSON of the routes after this text
  static const String marker = '__DOX_ROUTES__';

  /// run the command. Sets exit code 1 when there is no app or the
  /// script fails.
  Future<void> run(List<String> args) async {
    bool json = args.contains('--json');
    List<String> unknown = <String>[
      for (String arg in args)
        if (arg != '--json') arg,
    ];
    if (unknown.isNotEmpty) {
      _err.writeln(
        'Unknown option: ${unknown.join(' ')}. Usage: dox route:list [--json]',
      );
      exitCode = 1;
      return;
    }
    LoadedRoutes? loaded = await load('route:list');
    if (loaded == null) return;
    List<RouteRow> rows = loaded.rows;
    if (json) {
      print(
        jsonEncode(<Map<String, Object?>>[
          for (RouteRow row in rows) row.toJson(),
        ]),
      );
      return;
    }
    print(table(rows));
  }

  /// The routes of the app, or null when they do not load. Then the
  /// reason is on [_err], for [command], and the exit code is 1.
  ///
  /// With [docs], each route also has the shape of its request and its
  /// answer, and the result has the schemas that they use.
  Future<LoadedRoutes?> load(String command, {bool docs = false}) async {
    String root = Directory.current.path;
    String? name = appPackageName();
    if (name == null || !File('$root/lib/config/app.dart').existsSync()) {
      _err.writeln(
        'No Dox app found here. Run `dox $command` in the app folder '
        '(it needs pubspec.yaml and lib/config/app.dart).',
      );
      exitCode = 1;
      return null;
    }
    String file = command.replaceAll(':', '_');
    File script = File('$root/.dart_tool/dox/$file.dart');
    script.createSync(recursive: true);
    script.writeAsStringSync(
      scriptSource(
        name,
        command: command,
        // an older dox_core can not tell the shapes of a route
        docs:
            docs &&
            (LiveReload.coreHas(root, 'openapi/openapi_route_reader.dart') ??
                true),
        registry: File('$root/lib/generated/openapi.g.dart').existsSync(),
      ),
    );
    ProcessResult result = await Process.run(dartExecutable(), <String>[
      'run',
      script.path,
    ]);
    String out = result.stdout.toString();
    String? data = findData(out);
    if (result.exitCode != 0 || data == null) {
      String err = result.stderr.toString();
      _err.writeln('Could not load the routes. The route script failed:');
      _err.write(out);
      _err.write(err);
      if ('$out$err'.contains("'loadRoutes' isn't defined")) {
        _err.writeln(
          'Your dox_core is too old: it has no Dox().loadRoutes(). '
          'Run `dart pub upgrade dox_core`.',
        );
      }
      exitCode = 1;
      return null;
    }
    return LoadedRoutes.fromJson(jsonDecode(data) as Map<String, dynamic>);
  }

  /// the JSON after the last [marker] in the script output, up to the
  /// end of that line, or null. App output before it may have no newline.
  static String? findData(String out) {
    int start = out.lastIndexOf(marker);
    if (start < 0) return null;
    start += marker.length;
    int end = out.indexOf('\n', start);
    return out.substring(start, end < 0 ? out.length : end).trim();
  }

  /// the routes as a text table, one route per line
  static String table(List<RouteRow> rows) {
    if (rows.isEmpty) return 'The app has no routes.';
    List<List<String>> cells = <List<String>>[
      <String>['METHOD', 'PATH', 'NAME', 'HANDLER', 'MIDDLEWARE'],
      for (RouteRow row in rows)
        <String>[
          row.method,
          row.path,
          row.name ?? '',
          row.handler,
          row.middleware.join(', '),
        ],
    ];
    List<int> widths = List<int>.filled(5, 0);
    for (List<String> line in cells) {
      for (int i = 0; i < line.length; i++) {
        if (line[i].length > widths[i]) widths[i] = line[i].length;
      }
    }
    StringBuffer out = StringBuffer();
    for (List<String> line in cells) {
      List<String> padded = <String>[
        for (int i = 0; i < line.length; i++)
          i == line.length - 1 ? line[i] : line[i].padRight(widths[i]),
      ];
      out.writeln(padded.join('  ').trimRight());
    }
    out.write('\n${rows.length} routes');
    return out.toString();
  }

  /// the script that runs inside the app. It only collects raw text.
  /// [RouteRow] turns that text into short labels.
  /// With [docs] it also asks the OpenAPI reader of dox_core for the shape
  /// of each route, so the shapes are the same as in `/openapi.json`.
  /// [registry] is true when the app has the generated `openApiRegistry`.
  static String scriptSource(
    String package, {
    String command = 'route:list',
    bool docs = false,
    bool registry = false,
  }) {
    String imports = !docs
        ? ''
        : '''
import 'package:dox_core/openapi/openapi_route_reader.dart';
import 'package:dox_openapi/dox_openapi.dart';
${registry ? "import 'package:$package/generated/openapi.g.dart' as generated;\n" : ''}''';
    return '''
// Made by `dox $command`. Do not edit, it is written again each time.
// ignore_for_file: type=lint
import 'dart:convert';
import 'dart:io';

import 'package:dox_core/dox_core.dart';
import 'package:dox_core/router/route_data.dart';
import 'package:$package/config/app.dart';
$imports
Future<void> main() async {
  Dox().initialize(appConfig);
  AppRoutes loaded = Dox().loadRoutes();
${docs ? _docsSetup(registry) : ''}  List<Map<String, Object?>> out = <Map<String, Object?>>[
    for (RouteData r in loaded.routes) ${docs ? '<String, Object?>{..._route(r, r.method), ..._shape(r)}' : '_route(r, r.method)'},
    for (RouteData r in loaded.fallbacks) _route(r, 'FALLBACK'),
    for (MapEntry<String, Function> m in loaded.mounts.entries)
      <String, Object?>{
        'method': 'MOUNT',
        'path': m.key,
        'handler': m.value.toString(),
        // `Route.mount(..., middleware: true)` runs the global middleware
        'middleware': <String>[
          if (loaded.mountsWithMiddleware.contains(m.key))
            for (Object? g in Dox().config.globalMiddleware) _text(g),
        ],
      },
    ..._statics(loaded),
  ];
  Map<String, Object?> result = <String, Object?>{
    'routes': out,
    ${docs ? "'schemas': reader.config.registry.schemas," : ''}
  };
  stdout.writeln('$marker\${jsonEncode(result)}');
  await stdout.flush();
  // a config may open a connection that keeps the process alive
  exit(0);
}

Map<String, Object?> _route(RouteData r, String method) {
  Object? c = r.controllers;
  List<dynamic> list = c is List ? c : <dynamic>[c];
  Object? last = list.isEmpty ? null : list.last;
  String? action;
  try {
    action = r.action?.toString();
  } catch (_) {
    // the controller is not in the container: show the raw handler
  }
  return <String, Object?>{
    'method': method,
    'path': r.domain == null ? r.path : '\${r.domain}\${r.path}',
    'name': r.name,
    'handler': _text(last),
    'controller': last is ControllerAction ? '\${last.controller}' : null,
    'action': action,
    'websocket': r.isWebSocket,
    'middleware': <String>[
      for (int i = 0; i < list.length - 1; i++) _text(list[i]),
    ],
  };
}

String _text(Object? item) {
  return item is Function ? item.toString() : '\${item.runtimeType}';
}

/// the folders of `Route.staticFiles`. They have no middleware.
List<Map<String, Object?>> _statics(dynamic loaded) {
  List<dynamic> folders;
  try {
    folders = loaded.statics as List<dynamic>;
  } on NoSuchMethodError {
    // an older dox_core does not give them
    return <Map<String, Object?>>[];
  }
  String app = '\${Directory.current.path}\${Platform.pathSeparator}';
  return <Map<String, Object?>>[
    for (dynamic folder in folders)
      <String, Object?>{
        'method': 'STATIC',
        'path': '\${folder.domain ?? ''}/\${folder.prefix.join('/')}',
        'handler': (folder.root as String).replaceFirst(app, ''),
        'middleware': <String>[],
      },
  ];
}
${docs ? _shapeSource : ''}''';
  }

  /// The reader takes the registry of the app config, else the generated
  /// one, like `Dox().writeOpenApi`.
  static String _docsSetup(bool registry) {
    String fallback = registry
        ? 'generated.openApiRegistry'
        : 'config.registry';
    return '''
  OpenApiConfig config = Dox().config.openApi;
  reader = OpenApiRouteReader(
    OpenApiConfig(
      securityByMiddleware: config.securityByMiddleware,
      registry: config.registry.operations.isEmpty
          ? $fallback
          : config.registry,
    ),
  );
''';
  }

  static const String _shapeSource = r'''

late OpenApiRouteReader reader;

/// what the route reads and gives, from the code of its controller
Map<String, Object?> _shape(RouteData r) {
  const SchemaResolver resolver = SchemaResolver();
  RouteDoc? doc;
  try {
    if (!r.isWebSocket && PathConverter.isSupportedMethod(r.method)) {
      doc = reader.read(r);
    }
  } catch (_) {
    // no docs for this route: it is still in the list
  }
  Map<String, Object?> shape = <String, Object?>{
    // the names come from the path, the types from the docs
    if (r.paramNames.isNotEmpty)
      'params': <Map<String, Object?>>[
        for (String name in r.paramNames)
          <String, Object?>{
            'name': name,
            if (doc?.params[name] != null)
              'schema': resolver.resolve(doc!.params[name]!),
          },
      ],
  };
  try {
    if (doc == null) return shape;
    Object? request = doc.body ?? doc.query;
    Object? answer;
    for (MapEntry<int, ResponseDoc> entry in doc.responses.entries) {
      if (entry.key < 200 || entry.key > 299) continue;
      answer ??= entry.value.schema;
    }
    return <String, Object?>{
      ...shape,
      'operation': doc.operationId,
      if (request != null) 'request': resolver.resolve(request),
      if (request != null) 'request_in': doc.body == null ? 'query' : 'body',
      if (answer != null) 'response': resolver.resolve(answer),
    };
  } catch (_) {
    return shape;
  }
}
''';
}

/// the routes of an app, see [RouteList.load]
class LoadedRoutes {
  const LoadedRoutes(this.rows, this.schemas);

  final List<RouteRow> rows;

  /// name => JSON Schema, only with `docs`
  final Map<String, dynamic> schemas;

  /// from the JSON that the script prints
  factory LoadedRoutes.fromJson(Map<String, dynamic> json) {
    return LoadedRoutes(<RouteRow>[
      for (Object? item in json['routes'] as List<dynamic>)
        RouteRow.fromJson(item as Map<String, dynamic>),
    ], json['schemas'] as Map<String, dynamic>? ?? const <String, dynamic>{});
  }
}

/// one route for the table, with short labels
class RouteRow {
  RouteRow({
    required this.method,
    required this.path,
    required this.name,
    required this.handler,
    required this.middleware,
    this.operation,
    this.shape = const <String, Object?>{},
  });

  final String method;
  final String path;
  final String? name;
  final String handler;
  final List<String> middleware;

  /// `Class.method` when the docs know the controller, else another text
  final String? operation;

  /// `params`, `request`, `request_in` and `response`, only the ones that
  /// are known
  final Map<String, Object?> shape;

  /// from one item of the script JSON. The script sends the raw
  /// `toString()` of the functions, like
  /// `Closure: () => String from Function 'pong':.`
  factory RouteRow.fromJson(Map<String, dynamic> json) {
    String handler = json['handler'] as String? ?? '';
    String? action = json['action'] as String?;
    String? controller = json['controller'] as String?;
    return RouteRow(
      method: json['method'] as String,
      path: json['path'] as String,
      name: json['name'] as String?,
      handler: json['websocket'] == true
          ? 'WebSocket'
          : handlerLabel(handler, action, controller),
      middleware: <String>[
        for (Object? item in json['middleware'] as List<dynamic>)
          label(item as String),
      ],
      operation: json['operation'] as String?,
      shape: <String, Object?>{
        for (String key in const <String>[
          'params',
          'request',
          'request_in',
          'response',
        ])
          if (json[key] != null) key: json[key],
      },
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'method': method,
      'path': path,
      'name': name,
      'handler': handler,
      'middleware': middleware,
    };
  }

  /// `UserController.index` for a controller route, else the function
  /// name, or `Closure` for a function with no name.
  static String handlerLabel(
    String handler,
    String? action,
    String? controller,
  ) {
    // `Route.get<C>(path, (C c) => c.index)`
    if (controller != null) {
      return action == null ? controller : '$controller.${label(action)}';
    }
    // `(C c) => c.index`: the action is the method that the function picks
    if (action != null && action != handler) {
      RegExpMatch? type = _firstParam.firstMatch(handler);
      String method = label(action);
      return type == null ? method : '${type.group(1)}.$method';
    }
    return label(handler);
  }

  /// the name of a function from its `toString()`, `Closure` when it has
  /// none. Any other text is a class name and stays.
  static String label(String text) {
    if (!text.startsWith('Closure:')) return text;
    return _functionName.firstMatch(text)?.group(1) ?? 'Closure';
  }

  static final RegExp _functionName = RegExp(r"from Function '([^']+)'");

  static final RegExp _firstParam = RegExp(r'^Closure: \(([\w$]+)\)');
}
