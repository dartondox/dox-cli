import 'dart:async';
import 'dart:io';

import 'package:dox/src/tools/builder_watch.dart';
import 'package:test/test.dart';

class _FakeProcess implements Process {
  _FakeProcess(this.code, this.ends);

  final int code;

  /// runs when the process ends
  final void Function() ends;
  bool killed = false;

  @override
  Future<int> get exitCode async {
    ends();
    return code;
  }

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => killed = true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// gives a watch that ends with the next code of [codes]. A test ends its
/// run with the code 1, which turns the watch off.
class _Watches {
  _Watches(this.codes, {List<Duration>? up}) : up = up ?? <Duration>[];

  final List<int> codes;

  /// how long each watch stays up, the next ones end at once
  final List<Duration> up;

  int starts = 0;
  int builds = 0;
  int off = 0;
  int pauses = 0;
  bool stopping = false;
  final List<String> lines = <String>[];
  final List<_FakeProcess> processes = <_FakeProcess>[];
  DateTime time = DateTime(2027);

  Future<Process> start() async {
    int i = starts++;
    Duration stays = i < up.length ? up[i] : Duration.zero;
    _FakeProcess process = _FakeProcess(codes[i], () => time = time.add(stays));
    processes.add(process);
    return process;
  }

  Future<void> run() {
    BuilderWatch watch = BuilderWatch(
      start: start,
      onStart: () => builds++,
      onPause: () => pauses++,
      onOff: () => off++,
      isStopping: () => stopping,
      delay: Duration.zero,
      pause: Duration.zero,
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
    _Watches watches = _Watches(<int>[0, 1]);
    await watches.run();
    expect(watches.starts, 2);
    expect(watches.builds, 2);
    expect(watches.lines.first, contains('starts it again'));
  });

  test('another exit code turns code generation off', () async {
    _Watches watches = _Watches(<int>[1]);
    await watches.run();
    expect(watches.starts, 1);
    expect(watches.off, 1);
    expect(watches.lines.single, contains('Code generation is off'));
  });

  test('many quick stops in a row make it wait, not give up', () async {
    _Watches watches = _Watches(<int>[0, 0, 0, 0, 0, 0, 1]);
    await watches.run();
    // it still starts after the 3rd stop: only the exit code 1 turns it off
    expect(watches.starts, 7);
    expect(watches.off, 1);
    // the 4th, 5th and 6th stop
    expect(watches.pauses, 3);
    expect(watches.lines.join(), contains('dox waits 0 seconds before'));
  });

  test('two watches with slow turns also make it wait', () async {
    _Watches watches = _Watches(<int>[
      0,
      0,
      0,
      0,
      0,
      1,
    ], up: List<Duration>.filled(5, const Duration(seconds: 90)));
    await watches.run();
    expect(watches.pauses, 2);
  });

  test('a watch that stayed up starts the count again', () async {
    _Watches watches = _Watches(
      <int>[0, 0, 0, 0, 0, 0, 0, 1],
      up: <Duration>[
        Duration.zero,
        Duration.zero,
        Duration.zero,
        const Duration(minutes: 2),
      ],
    );
    await watches.run();
    // stops 1 to 3 are quick, the 4th watch stayed up, then 3 more quick
    // ones: only the last of those waits
    expect(watches.pauses, 1);
  });

  test('a watch that starts while dox stops is killed', () async {
    _Watches watches = _Watches(<int>[0, 0]);
    BuilderWatch watch = BuilderWatch(
      start: () {
        // the stop signal comes during the start
        watches.stopping = true;
        return watches.start();
      },
      onStart: () {},
      onPause: () {},
      onOff: () {},
      isStopping: () => watches.stopping,
    );
    await watch.run();
    expect(watches.processes.single.killed, isTrue);
  });

  test('a start that fails turns code generation off', () async {
    int off = 0;
    await runZoned(
      BuilderWatch(
        start: () async => throw const ProcessException('dart', <String>[]),
        onStart: () {},
        onPause: () {},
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
