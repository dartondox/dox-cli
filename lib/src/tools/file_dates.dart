import 'dart:io';

/// Makes sure that the resident compiler reads each saved file again.
///
/// The compiler only reads a file again when its date is later than the
/// start of the last compile. A file can come with an older date: `mv`,
/// `cp -p`, some git tools, or an editor that writes a temporary file first.
/// The compiler then keeps the old code and says that all is well. So such
/// a file gets the date of now.
class FileDates {
  /// The last compile started before this time. Null while a compile runs:
  /// then nobody knows when it started.
  DateTime? _compiled;

  /// The dates that [renew] gave
  final Map<String, DateTime> _given = <String, DateTime>{};

  void compiling() => _compiled = null;

  void compiled({DateTime? now}) => _compiled = now ?? DateTime.now();

  /// A file event came for [file]. Gives false when the event only comes
  /// from the new date of an earlier [renew]: nobody saved the file.
  bool renew(File file) {
    try {
      FileStat stat = file.statSync();
      if (stat.type == FileSystemEntityType.notFound) return true;
      if (_given[file.path] == stat.modified) return false;
      DateTime? compiled = _compiled;
      if (compiled == null || !stat.modified.isAfter(compiled)) {
        file.setLastModifiedSync(DateTime.now());
        _given[file.path] = file.lastModifiedSync();
      }
    } on FileSystemException catch (error) {
      if (file.existsSync()) {
        print('\x1B[33m[Dox] Restart dox to load this file: $error\x1B[0m');
      }
    }
    return true;
  }
}
