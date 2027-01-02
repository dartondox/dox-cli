import 'dart:convert';
import 'dart:io';

import '../utils/build_hint.dart';
import '../utils/run_script.dart';
import 'contract_compare.dart';
import 'describe.dart';
import 'server_serve.dart';

/// `dox describe:check <file>`: compares the routes of the app with a file
/// that `dox describe routes` wrote before. A change that breaks a client
/// gives exit code 1, and so does each error.
class DescribeCheck {
  DescribeCheck({StringSink? err, Describe? describe})
    : _err = err ?? stderr,
      _describe = describe ?? Describe(err: err);

  final StringSink _err;
  final Describe _describe;

  /// written by dox_builder. Without it, no route has a shape.
  static const String _registry = 'lib/generated/openapi.g.dart';

  Future<void> run(List<String> args) async {
    try {
      await _run(args.first);
    } on Exception catch (error) {
      _fail('Could not check the app: $error');
    }
  }

  Future<void> _run(String path) async {
    Map<String, dynamic>? before = _read(path);
    if (before == null) return;
    if (!await _isBuilt()) {
      return _fail(
        'The build check failed, see above. '
        'Run `dox build_runner:build`, then this command again.',
      );
    }
    Map<String, dynamic>? after = await _describe.readRoutes('describe:check');
    if (after == null) return;
    // a check with no shapes finds nothing, and CI must not pass with it
    if (!File(_registry).existsSync() &&
        _hasShape(before) &&
        !_hasShape(after)) {
      return _fail(
        'The routes have no shapes, because there is no $_registry. '
        'Run `dox build_runner:build`, then this command again.',
      );
    }
    if (!_hasShape(before) && _hasShape(after, _names(before))) {
      return _fail(
        '$path has no shapes, but the app has them. Run '
        '`dox build_runner:build`, then write the file again: '
        'dox describe routes --pretty > $path',
      );
    }
    ContractCompare compare = ContractCompare(before, after)..run();
    _print(path, compare);
  }

  /// True when the generated files are what a build makes now, or when the
  /// app has no build_runner. build_runner compares the contents and writes
  /// no generated file. File times can not tell it: in a new clone all
  /// files have the same age, and a build with no change writes nothing.
  Future<bool> _isBuilt() async {
    File pubspec = File('pubspec.yaml');
    if (!pubspec.existsSync() ||
        !pubspec.readAsStringSync().contains('build_runner')) {
      return true;
    }
    // a second build_runner stops the watch of `dox serve`, and the watch
    // keeps the files new
    if (isBuildRunnerRunning()) return true;
    _err.writeln('Checking the generated files...');
    ProcessResult result = await Process.run(dartExecutable(), <String>[
      ...buildRunnerBuildArgs,
      '--only-check',
    ]);
    if (result.exitCode == 0) return true;
    _err.write(result.stdout);
    _err.write(result.stderr);
    return false;
  }

  /// The JSON in the file [path], or null after an error.
  Map<String, dynamic>? _read(String path) {
    String again = 'Write it with `dox describe routes --pretty > $path`.';
    File file = File(path);
    if (!file.existsSync()) {
      _fail('There is no file $path. $again');
      return null;
    }
    Object? json;
    try {
      json = jsonDecode(file.readAsStringSync());
    } on FormatException {
      _fail('$path is not JSON. $again');
      return null;
    }
    Object? dox = json is Map ? json['dox'] : null;
    Object? format = dox is Map ? dox['describe'] : null;
    if (json is! Map<String, dynamic> || format is! int) {
      _fail('$path is not the output of `dox describe`. $again');
      return null;
    }
    if (format > Describe.format) {
      _fail(
        '$path is from a newer dox CLI (format $format, this one reads '
        '${Describe.format}). Run `dox update`.',
      );
      return null;
    }
    if (!_hasRoutes(json['routes'])) {
      _fail('$path has no routes to compare. $again');
      return null;
    }
    return json;
  }

  /// True for a list in which each item has a method and a path.
  bool _hasRoutes(Object? routes) {
    if (routes is! List<dynamic>) return false;
    for (Object? route in routes) {
      if (route is! Map<String, dynamic> ||
          route['method'] is! String ||
          route['path'] is! String) {
        return false;
      }
    }
    return true;
  }

  /// The routes of [json], like `GET /users`.
  Set<String> _names(Map<String, dynamic> json) {
    return <String>{
      for (Object? route in json['routes'] as List<dynamic>)
        if (route is Map) '${route['method']} ${route['path']}',
    };
  }

  /// True when a route tells its request or its answer. With [names], only
  /// these routes count.
  bool _hasShape(Map<String, dynamic> json, [Set<String>? names]) {
    for (Object? route in json['routes'] as List<dynamic>) {
      if (route is Map &&
          (names == null ||
              names.contains('${route['method']} ${route['path']}')) &&
          (route['request'] != null || route['response'] != null)) {
        return true;
      }
    }
    return false;
  }

  void _print(String path, ContractCompare compare) {
    if (compare.notes.isNotEmpty) {
      print('Not compared, because a shape is not known:');
      for (String note in compare.notes) {
        print('  $note');
      }
      print('');
    }
    if (compare.breaks.isEmpty) {
      print(
        compare.notes.isEmpty
            ? 'No breaks: the app still does what $path says.'
            : 'No breaks found in the parts that were compared.',
      );
      return;
    }
    print('These changes break clients of the API in $path:');
    for (String line in compare.breaks) {
      print('  $line');
    }
    print('');
    print(
      'Breaks: ${compare.breaks.length}. If you want these changes, write '
      'the file again: dox describe routes --pretty > $path',
    );
    exitCode = 1;
  }

  void _fail(String message) {
    _err.writeln(message);
    exitCode = 1;
  }
}
