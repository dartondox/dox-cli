import 'shape_compare.dart';

/// Compares the routes of two `dox describe` outputs. The question is
/// always: does a client that works with the old app stop working?
class ContractCompare {
  ContractCompare(this.before, this.after);

  final Map<String, dynamic> before;
  final Map<String, dynamic> after;

  /// one line for each change that breaks a client
  final Set<String> breaks = <String>{};

  /// one line for each shape that can not be compared
  final Set<String> notes = <String>{};

  static final RegExp _rest = RegExp(r'\{[^{}/]+\*\}');
  static final RegExp _param = RegExp(r'\{[^{}/*]+\}');
  static final RegExp _optional = RegExp(r'/?\{[^{}/]+\?\}');
  static final RegExp _lastParam = RegExp(r'\{\}$');
  static final RegExp _domain = RegExp(r' [^/ ]+/');

  void run() {
    Map<String, Map<String, dynamic>> routes = <String, Map<String, dynamic>>{};
    for (Map<String, dynamic> route in _routes(after)) {
      for (String url in _urls(route)) {
        // the app uses the first route that matches
        routes[url] ??= route;
      }
    }
    for (Map<String, dynamic> route in _routes(before)) {
      List<String> urls = _urls(route);
      List<Map<String, dynamic>> found = <Map<String, dynamic>>[
        for (String url in urls) ?_find(routes, url),
      ];
      String name = '${route['method']} ${route['path']}';
      if (found.isEmpty) {
        breaks.add('$name: the route was removed');
      } else if (found.length < urls.length) {
        breaks.add('$name: the optional part of the path changed');
      }
      for (Map<String, dynamic> now in found.toSet()) {
        _compare(name, route, now);
      }
    }
  }

  /// A fallback only answers the URLs that no route has, so it is no part
  /// of the contract.
  List<Map<String, dynamic>> _routes(Map<String, dynamic> json) {
    return <Map<String, dynamic>>[
      for (Object? route in json['routes'] as List<dynamic>)
        if (route is Map<String, dynamic> && route['method'] != 'FALLBACK')
          route,
    ];
  }

  /// The method and the path with no param names. An optional param gives
  /// two: `/greet/{name?}` is `/greet/{}` and `/greet`.
  List<String> _urls(Map<String, dynamic> route) {
    String path = route['path'] as String;
    String short = path.replaceAll(_optional, '');
    return <String>[
      for (String item in <String>{path, short.isEmpty ? '/' : short})
        '${route['method']} '
            '${item.replaceAll(_rest, '{*}').replaceAll(_param, '{}')}',
    ];
  }

  /// The route for [url]. `/files/{path*}` also takes the URLs of
  /// `/files/{name}`, and a route with no domain those of each domain.
  Map<String, dynamic>? _find(
    Map<String, Map<String, dynamic>> routes,
    String url,
  ) {
    String wide = url.replaceFirst(_lastParam, '{*}');
    return routes[url] ??
        routes[wide] ??
        routes[url.replaceFirst(_domain, ' /')] ??
        routes[wide.replaceFirst(_domain, ' /')];
  }

  void _compare(
    String name,
    Map<String, dynamic> old,
    Map<String, dynamic> now,
  ) {
    _params(name, old['params'], now['params']);
    Object? from = old['request_in'];
    Object? to = now['request_in'];
    if (from != null && to != null && from != to) {
      breaks.add('$name: the fields moved from the $from to the $to');
    } else {
      String place = '${to ?? from}';
      _shape(name, answer: false, text: place == 'query')
        ..compare(old['request'], now['request'], place)
        ..addTo(breaks, notes);
    }
    _shape(name, answer: true)
      ..compare(old['response'], now['response'], 'answer')
      ..addTo(breaks, notes);
  }

  /// The params match by position, because the name is not in the URL.
  void _params(String name, Object? old, Object? now) {
    if (old is! List || now is! List || old.length != now.length) return;
    for (int i = 0; i < old.length; i++) {
      Object? a = old[i];
      Object? b = now[i];
      if (a is! Map || b is! Map) continue;
      _shape(name, answer: false, text: true)
        ..compare(a['schema'], b['schema'], 'path.${a['name']}')
        ..addTo(breaks, notes);
    }
  }

  ShapeCompare _shape(String route, {required bool answer, bool text = false}) {
    return ShapeCompare(
      route,
      _schemas(before),
      _schemas(after),
      answer: answer,
      text: text,
    );
  }

  Map<String, dynamic> _schemas(Map<String, dynamic> json) {
    Object? schemas = json['schemas'];
    return schemas is Map<String, dynamic>
        ? schemas
        : const <String, dynamic>{};
  }
}
