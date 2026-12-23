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
    required this.onOff,
    required this.isStopping,
    this.delay = const Duration(seconds: 1),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// Starts one `build_runner watch`.
  final Future<Process> Function() start;

  /// Runs before each start: a build runs now.
  final void Function() onStart;

  /// Runs when there is no watch any more.
  final void Function() onOff;

  /// True when dox stops. Then nothing starts.
  final bool Function() isStopping;

  final Duration delay;
  final DateTime Function() _now;

  /// Two watches of one app replace each other with no end, so there is a
  /// limit: [_limit] restarts in [_window].
  static const int _limit = 3;
  static const Duration _window = Duration(seconds: 60);

  final List<DateTime> _restarts = <DateTime>[];

  /// Ends when the watch is off.
  Future<void> run() async {
    while (!isStopping()) {
      onStart();
      int code;
      try {
        code = await (await start()).exitCode;
      } catch (e) {
        _off('build_runner did not start: $e');
        return;
      }
      // Ctrl+C also ends the watch, a short time before dox knows it
      await Future<void>.delayed(delay);
      if (isStopping()) return;
      if (code != 0) {
        _off('build_runner stopped with exit code $code.');
        return;
      }
      DateTime now = _now();
      _restarts.removeWhere((DateTime t) => now.difference(t) >= _window);
      if (_restarts.length >= _limit) {
        _off(
          'Another build_runner stopped the watch too many times. Is a '
          'second `dox serve` or `build_runner watch` running?',
        );
        return;
      }
      _restarts.add(now);
      print(
        '\x1B[34m[Dox] Another build_runner command stopped the watch, '
        'dox starts it again..\x1B[0m',
      );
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
