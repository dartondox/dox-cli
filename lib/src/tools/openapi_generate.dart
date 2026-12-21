import 'dart:io';

import '../utils/run_script.dart';
import '../utils/utils.dart';
import 'live_reload.dart';

/// `dox openapi:generate [dir]`: writes `openapi.json` and `openapi.yaml`
/// (default `storage/openapi`). It runs the app's `bin/openapi.dart`, or a
/// script of its own when the app has no such file.
Future<void> openApiGenerate(List<String> args) async {
  await _run(
    'openapi:generate',
    args,
    '''
  await Dox().writeOpenApi(args.isEmpty ? 'storage/openapi' : args.first$_types);''',
    own: 'bin/openapi.dart',
  );
}

/// `dox client:generate <file>`: writes a typed API client of the app
/// routes into [args], one file. A `.dart` file is for Flutter and Dart, a
/// `.ts` file for TypeScript.
Future<void> clientGenerate(List<String> args) async {
  String path = args.first;
  String? language = switch (path.split('.').last) {
    'dart' => 'dart',
    'ts' => 'typescript',
    _ => null,
  };
  if (language == null) {
    return _fail(
      'Give a file that ends with .dart (Flutter) or .ts (TypeScript), '
      'for example ../app/lib/api.dart',
    );
  }
  File file = File(path);
  // `dox client:generate ../app/lib/main.dart` must not delete an app
  if (file.existsSync() && !file.readAsStringSync().contains(clientMark)) {
    return _fail(
      '$path is not a file that Dox made, so it stays as it is. '
      'Give another name, or delete the file first.',
    );
  }
  if (!_hasClient) {
    return _fail(
      'This command needs dox_core 3.3.0 or later. '
      'Run `dart pub upgrade dox_core`.',
    );
  }
  int? code = await _run('client:generate', args, '''
  await Dox().writeClient(ClientLanguage.$language, args.first$_types);''');
  if (code != 0) return;
  print('Wrote $path');
  if (!File(_registry).existsSync()) {
    stderr.writeln(
      'The client has no types, because $_registry is missing. '
      'Run `dox build_runner:build`, then this command again.',
    );
  }
}

/// The types that dox_builder found in the code of the app.
const String _registry = 'lib/generated/openapi.g.dart';

/// False when the dox_core of the app is too old for a client. Without a
/// package config, `dart run` says what is wrong.
bool get _hasClient {
  return LiveReload.coreHas(
        Directory.current.path,
        'openapi/client/client_generator.dart',
      ) ??
      true;
}

/// The argument for the types, so an app needs no `openApi:` in its config.
/// An older dox_core does not have it.
String get _types {
  return _hasClient && File(_registry).existsSync()
      ? ', registry: openApiRegistry'
      : '';
}

/// A line at the top of each client that dox_core made.
const String clientMark = '// Made by Dox from the routes of the app.';

/// Runs [body] in the app, or the file [own] of the app when it is there.
/// The CLI can not import the app, so it writes a small script into
/// `.dart_tool/dox/`, like `dox route:list`. Gives the exit
/// code, or null when there is no app.
Future<int?> _run(
  String command,
  List<String> args,
  String body, {
  String? own,
}) async {
  String script = own ?? '';
  if (own == null || !File(own).existsSync()) {
    String? name = appPackageName();
    if (name == null || !File('lib/config/app.dart').existsSync()) {
      _fail(
        'No Dox app found here. Run `dox $command` in the app folder '
        '(it needs pubspec.yaml and lib/config/app.dart).',
      );
      return null;
    }
    script = '.dart_tool/dox/${command.replaceAll(':', '_')}.dart';
    File(script)
      ..createSync(recursive: true)
      ..writeAsStringSync(scriptSource(command, name, body));
  }
  int code = await runScript(script, args);
  if (code != 0) exitCode = code;
  return code;
}

/// The script that runs [body] in the app [package].
String scriptSource(String command, String package, String body) {
  String types = body.contains('openApiRegistry')
      ? "import 'package:$package/generated/openapi.g.dart';\n"
      : '';
  return '''
// Made by `dox $command`. Do not edit, it is written again each time.
import 'dart:io';

import 'package:dox_core/dox_core.dart';
import 'package:$package/config/app.dart';
$types
Future<void> main(List<String> args) async {
  Dox().initialize(appConfig);
$body
  // a provider may have a connection that keeps the process alive
  exit(0);
}
''';
}

void _fail(String message) {
  stderr.writeln(message);
  exitCode = 1;
}
