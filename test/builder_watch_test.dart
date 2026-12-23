import 'dart:async';
import 'dart:io';

import 'package:dox/src/tools/builder_watch.dart';
import 'package:test/test.dart';

class _FakeProcess implements Process {
  _FakeProcess(int code) : exitCode = Future<int>.value(code);

  @override
  final Future<int> exitCode;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// gives a watch that ends with the next code of [codes]
class _Watches {
  _Watches(this.codes, {this.gap = Duration.zero});

  final List<int> codes;

  /// the time between two starts
  final Duration gap;

  int starts = 0;
  int builds = 0;
  int off = 0;
  bool stopping = false;
  final List<String> lines = <String>[];
  DateTime time = DateTime(2027);

  Future<Process> start() async {
    time = time.add(gap);
    return _FakeProcess(codes[starts++]);
  }

  Future<void> run() {
    BuilderWatch watch = BuilderWatch(
      start: start,
      onStart: () => builds++,
      onOff: () => off++,
      isStopping: () => stopping || starts >= codes.length,
      delay: Duration.zero,
      now: () => time,
    );
    return runZoned(
      watch.run,
      zoneSpecification: ZoneSpecification(
        print: (Zone self, ZoneDelegate parent, Zone zone, String line) {
          lines.add(line);
        },
      ),
    );
  }
}

void main() {
  test('starts the watch again after exit code 0', () async {
    _Watches watches = _Watches(<int>[0, 0]);
    await watches.run();
    expect(watches.starts, 2);
    expect(watches.builds, 2);
    expect(watches.off, 0);
    expect(watches.lines.single, contains('starts it again'));
  });

  test('another exit code turns code generation off', () async {
    _Watches watches = _Watches(<int>[1, 0]);
    await watches.run();
    expect(watches.starts, 1);
    expect(watches.off, 1);
    expect(watches.lines.single, contains('Code generation is off'));
  });

  test('gives up after 3 restarts in 60 seconds', () async {
    _Watches watches = _Watches(<int>[0, 0, 0, 0, 0, 0]);
    await watches.run();
    expect(watches.starts, 4);
    expect(watches.off, 1);
    expect(watches.lines.last, contains('too many times'));
  });

  test('restarts that are far apart have no limit', () async {
    _Watches watches = _Watches(<int>[
      0,
      0,
      0,
      0,
      0,
      0,
    ], gap: const Duration(seconds: 30));
    await watches.run();
    expect(watches.starts, 6);
    expect(watches.off, 0);
  });

  test('a start that fails turns code generation off', () async {
    int off = 0;
    await runZoned(
      BuilderWatch(
        start: () async => throw const ProcessException('dart', <String>[]),
        onStart: () {},
        onOff: () => off++,
        isStopping: () => false,
      ).run,
      zoneSpecification: ZoneSpecification(
        print: (Zone self, ZoneDelegate parent, Zone zone, String line) {},
      ),
    );
    expect(off, 1);
  });
}
