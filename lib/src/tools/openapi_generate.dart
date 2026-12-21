import 'dart:io';

import '../utils/run_script.dart';
import '../utils/utils.dart';

/// `dox openapi:generate [dir]`: writes `openapi.json` and `openapi.yaml`
/// (default `storage/openapi`). It runs the app's `bin/openapi.dart`, or a
/// script of its own when the app has no such file.
Future<void> openApiGenerate(List<String> args) async {
  await _run(
    'openapi:generate',
    args,
    '''
  await Dox().writeOpenApi(args.isEmpty ? 'storage/openapi' : args.first);''',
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
  int? code = await _run('client:generate', args, '''
  await Dox().writeClient(ClientLanguage.$language, args.first);''');
  if (code == 0) {
    print('Wrote $path');
  } else if (code != null) {
    stderr.writeln('This command needs dox_core 3.3.0 or later.');
  }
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
  return '''
// Made by `dox $command`. Do not edit, it is written again each time.
import 'dart:io';

import 'package:dox_core/dox_core.dart';
import 'package:$package/config/app.dart';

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
