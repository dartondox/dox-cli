import 'dart:io';

import 'package:dox/src/command_registry.dart';
import 'package:dox/src/tools/openapi_generate.dart';
import 'package:dox/src/types.dart';
import 'package:test/test.dart';

void main() {
  late Directory tempDir;
  late Directory originalCwd;

  setUp(() {
    originalCwd = Directory.current;
    tempDir = Directory.systemTemp.createTempSync('dox_client_test_');
    Directory.current = tempDir;
  });

  tearDown(() {
    exitCode = 0;
    Directory.current = originalCwd;
    tempDir.deleteSync(recursive: true);
  });

  /// a fake app: its `dox_core` writes what it was asked to do
  void makeApp() {
    File('pubspec.yaml').writeAsStringSync('name: blog\n');
    void write(String path, String text) {
      File(path)
        ..createSync(recursive: true)
        ..writeAsStringSync(text);
    }

    write('lib/config/app.dart', 'const String appConfig = "";');
    write('core/lib/dox_core.dart', '''
import 'dart:io';
enum ClientLanguage { dart, typescript }
class Dox {
  void initialize(String config) {}
  Future<void> writeClient(ClientLanguage language, String path,
          {String? registry}) async =>
      File(path).writeAsStringSync('$clientMark \$registry \$language');
  Future<void> writeOpenApi(String dir, {String? registry}) async =>
      File('openapi.txt').writeAsStringSync(dir);
}
''');
    write('core/lib/openapi/client/client_generator.dart', '');
    write('.dart_tool/package_config.json', '''
{"configVersion": 2, "packages": [
  {"name": "blog", "rootUri": "../", "packageUri": "lib/", "languageVersion": "3.13"},
  {"name": "dox_core", "rootUri": "../core", "packageUri": "lib/", "languageVersion": "3.13"}
]}''');
  }

  test('client:generate needs one file', () {
    CommandDefinition command = CommandRegistry.findCommand('client:generate')!;
    expect(command.validateArgs(<String>[]), isFalse);
    expect(command.validateArgs(<String>['api.dart']), isTrue);
    expect(command.validateArgs(<String>['a.dart', 'b.ts']), isFalse);
  });

  test('the end of the file name gives the language', () async {
    makeApp();
    await clientGenerate(<String>['api.dart']);
    expect(File('api.dart').readAsStringSync(), endsWith('.dart'));
    await clientGenerate(<String>['api.ts']);
    expect(File('api.ts').readAsStringSync(), endsWith('.typescript'));
    // a second run replaces the file
    await clientGenerate(<String>['api.ts']);
    expect(exitCode, 0);

    await clientGenerate(<String>['api.js']);
    expect(exitCode, 1);
    expect(File('api.js').existsSync(), isFalse);
  });

  test('the types of the app go in with no openApi config', () async {
    makeApp();
    await clientGenerate(<String>['api.dart']);
    expect(File('api.dart').readAsStringSync(), contains(' null '));

    File('lib/generated/openapi.g.dart')
      ..createSync(recursive: true)
      ..writeAsStringSync("const String openApiRegistry = 'types';");
    await clientGenerate(<String>['api.dart']);
    expect(File('api.dart').readAsStringSync(), contains(' types '));
    expect(exitCode, 0);
  });

  test('an old dox_core gives exit code 1 and no file', () async {
    makeApp();
    File('core/lib/openapi/client/client_generator.dart').deleteSync();
    await clientGenerate(<String>['api.dart']);
    expect(exitCode, 1);
    expect(File('api.dart').existsSync(), isFalse);
  });

  test('a file that Dox did not make stays', () async {
    makeApp();
    File('main.dart').writeAsStringSync('void main() {}');
    await clientGenerate(<String>['main.dart']);
    expect(exitCode, 1);
    expect(File('main.dart').readAsStringSync(), 'void main() {}');
  });

  test('no app gives exit code 1', () async {
    await clientGenerate(<String>['api.dart']);
    expect(exitCode, 1);
  });

  test('openapi:generate works with no bin/openapi.dart', () async {
    makeApp();
    await openApiGenerate(<String>[]);
    expect(File('openapi.txt').readAsStringSync(), 'storage/openapi');

    // the file of the app comes first
    File('bin/openapi.dart')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        "import 'dart:io';\n"
        "void main() => File('openapi.txt').writeAsStringSync('own');",
      );
    await openApiGenerate(<String>[]);
    expect(File('openapi.txt').readAsStringSync(), 'own');
  });
}
