import 'dart:convert';
import 'dart:io';

import 'contract_compare.dart';
import 'describe.dart';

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
    ContractCompare compare = ContractCompare(before, after)..run();
    _print(path, compare);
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

  bool _hasShape(Map<String, dynamic> json) {
    for (Object? route in json['routes'] as List<dynamic>) {
      if (route is Map &&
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
      print('No breaks: the app still does what $path says.');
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
