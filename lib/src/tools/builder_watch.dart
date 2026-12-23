import 'dart:async';
import 'dart:io';

/// Keeps `build_runner watch` running for `dox serve`.
///
/// build_runner stops the watch with exit code 0 when a second build_runner
/// command starts, for example `dox build_runner:build`. The watch then
/// starts again. It waits for the lock, so the other command can finish.
class BuilderWatch {
  BuilderWatch({
    required this.start,
    required this.onStart,
    required this.onPause,
    required this.onOff,
    required this.isStopping,
    this.delay = const Duration(seconds: 1),
    this.pause = const Duration(minutes: 1),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// Starts one `build_runner watch`.
  final Future<Process> Function() start;

  /// Runs before each start: a build runs now.
  final void Function() onStart;

  /// Runs before a long wait with no watch.
  final void Function() onPause;

  /// Runs when there is no watch any more.
  final void Function() onOff;

  /// True when dox stops. Then nothing starts.
  final bool Function() isStopping;

  final Duration delay;

  /// The wait after more than [_quickStops] stops in a row.
  final Duration pause;
  final DateTime Function() _now;

  /// A watch that another build_runner stops before [_stable] is one more
  /// stop in a row. After [_quickStops] of them, dox waits [pause] before
  /// each start. So two watches of one app can not replace each other fast,
  /// and a few builds of the user never turn code generation off. 2 minutes
  /// is longer than a turn of two watches: [pause] and the time that a
  /// watch needs to start.
  static const int _quickStops = 3;
  static const Duration _stable = Duration(minutes: 2);

  /// Ends when the watch is off.
  Future<void> run() async {
    int stops = 0;
    while (!isStopping()) {
      onStart();
      DateTime begin = _now();
      int code;
      try {
        Process process = await start();
        // the stop signal came while the process started
        if (isStopping()) {
          process.kill();
          return;
        }
        code = await process.exitCode;
      } catch (e) {
        _off('build_runner did not start: $e');
        return;
      }
      DateTime end = _now();
      // Ctrl+C also ends the watch, a short time before dox knows it
      await Future<void>.delayed(delay);
      if (isStopping()) return;
      if (code != 0) {
        _off('build_runner stopped with exit code $code.');
        return;
      }
      stops = end.difference(begin) >= _stable ? 1 : stops + 1;
      if (stops <= _quickStops) {
        print(
          '\x1B[34m[Dox] Another build_runner command stopped the watch, '
          'dox starts it again..\x1B[0m',
        );
        continue;
      }
      print(
        '\x1B[33m[Dox] Another build_runner stopped the watch $stops times in '
        'a row, so dox waits ${pause.inSeconds} seconds before it starts it '
        'again. Is a second '
        '`dox serve` or `build_runner watch` running?\x1B[0m',
      );
      onPause();
      await Future<void>.delayed(pause);
    }
  }

  void _off(String reason) {
    print(
      '\x1B[31m[Dox] $reason Code generation is off until you start '
      '`dox serve` again.\x1B[0m',
    );
    onOff();
  }
}
