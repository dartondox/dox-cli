import 'dart:io';

import 'package:path/path.dart' as path;

/// Knows which saves the last build of build_runner has seen.
///
/// A build reads the files when it starts. A file that is saved while the
/// build works gets old generated code from it. build_runner then builds
/// once more. Until that build ends, the new file and its generated part
/// do not fit together, and must not run.
class BuildTracker {
  BuildTracker(this.root, {DateTime? now}) : _seen = now ?? DateTime.now();

  /// The project folder.
  final String root;

  /// Generated code is up to date for every save before this time.
  DateTime _seen;

  /// When the build that runs now started. Null when no build runs.
  DateTime? _started;

  /// When the file events of the saves came, by the path in the project. An
  /// editor or git can keep an old time on the file itself.
  final Map<String, DateTime> _saves = <String, DateTime>{};

  /// build_runner waits 250 ms after the last file event before it builds,
  /// and an event comes up to 100 ms late on macOS. So a save this short
  /// before the "Starting build" line is not in that build.
  static const Duration _margin = Duration(milliseconds: 100);

  /// A file event came for [file], relative to the project.
  void saved(String file, {DateTime? now}) {
    _saves[file] = now ?? DateTime.now();
  }

  void started({DateTime? now}) => _started = now ?? DateTime.now();

  /// The build ended, good or failed.
  void ended() {
    DateTime? started = _started;
    _started = null;
    if (started != null) _setSeen(started.subtract(_margin));
  }

  /// No build came for the last saves, so none is needed for them.
  void noBuild({DateTime? now}) {
    _started = null;
    _setSeen(now ?? DateTime.now());
  }

  void _setSeen(DateTime time) {
    if (time.isAfter(_seen)) _seen = time;
    _saves.removeWhere((_, DateTime save) => !save.isAfter(_seen));
  }

  /// True when a build ended for every save.
  bool get upToDate => _saves.isEmpty;

  /// True when [file] has a generated part, like `user.model.g.dart` for
  /// `user.model.dart`, that is older than the last save of [file].
  bool isOld(String file, {DateTime? now}) {
    if (file.endsWith('.g.dart')) return false;
    String base = path.join(root, path.withoutExtension(file));
    if (!File('$base.g.dart').existsSync()) return false;
    if (_saves.containsKey(file)) return true;
    DateTime modified = File('$base.dart').statSync().modified;
    // a time in the future says nothing: the clock of a shared folder can
    // be another one
    return modified.isAfter(_seen) && !modified.isAfter(now ?? DateTime.now());
  }

  /// True when one of the files with a generated part in [generated] is
  /// newer than that part. It looks at the disk, because a file event can
  /// come late.
  bool anyOld(Iterable<String> generated, {DateTime? now}) {
    for (String part in generated) {
      if (!part.endsWith('.g.dart')) continue;
      String file = '${part.substring(0, part.length - 7)}.dart';
      if (isOld(file, now: now)) return true;
    }
    return false;
  }
}
