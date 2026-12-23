import 'dart:io';

import 'package:test/test.dart';

/// A package command runs in a new process. It must be able to start this
/// CLI again with no `dox` on PATH (`dox audit` runs `dox describe`).
void main() {
  test('a package command can start the CLI again', () async {
    Directory app = Directory.systemTemp.createTempSync('dox_cli_');
    addTearDown(() => app.deleteSync(recursive: true));
    File('${app.path}/pubspec.yaml').writeAsStringSync(
      'name: app\nenvironment:\n  sdk: ^3.10.0\n'
      'dox:\n  commands: package:app/commands.dart\n',
    );
    File('${app.path}/lib/commands.dart')
      ..createSync(recursive: true)
      ..writeAsStringSync(r'''
import 'dart:convert';
import 'dart:io';

class Again {
  String get name => 'again';
  String get usage => 'again';
  String get description => 'Start the CLI again';

  Future<void> run(List<String> args) async {
    List<String> cli = List<String>.from(
      jsonDecode(Platform.environment['DOX_CLI']!) as List,
    );
    ProcessResult result = await Process.run(cli.first, <String>[
      ...cli.sublist(1),
      '--version',
    ]);
    stdout.write('again: ${result.stdout}${result.stderr}');
    exitCode = result.exitCode;
  }
}

final List<Again> commands = <Again>[Again()];
''');
    ProcessResult get = await Process.run(Platform.resolvedExecutable, <String>[
      'pub',
      'get',
      '--offline',
    ], workingDirectory: app.path);
    expect(get.exitCode, 0, reason: '${get.stdout}${get.stderr}');

    String cli = Directory.current.path;
    ProcessResult result = await Process.run(
      Platform.resolvedExecutable,
      <String>[
        '--packages=$cli/.dart_tool/package_config.json',
        '$cli/bin/dox.dart',
        'again',
      ],
      workingDirectory: app.path,
    );
    expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
    expect('${result.stdout}', contains('again: '));
    expect('${result.stdout}', contains(RegExp(r'\d+\.\d+\.\d+')));
  }, timeout: const Timeout(Duration(minutes: 3)));
}
