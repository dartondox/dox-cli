import 'dart:io';

import 'package:dox/src/tools/file_dates.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

void main() {
  late Directory dir;
  late File file;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('dox_dates_');
    file = File(path.join(dir.path, 'a.dart'))..writeAsStringSync('');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('a file older than the last compile gets a new date', () {
    FileDates dates = FileDates();
    DateTime compiled = DateTime.now();
    dates.compiled(now: compiled);
    file.setLastModifiedSync(compiled.subtract(const Duration(hours: 1)));
    expect(dates.renew(file), isTrue);
    DateTime date = file.lastModifiedSync();
    expect(date.isAfter(compiled), isTrue);

    // the event of that new date is no save, the next save is one
    expect(dates.renew(file), isFalse);
    expect(file.lastModifiedSync(), date);
    file.setLastModifiedSync(date.add(const Duration(seconds: 1)));
    expect(dates.renew(file), isTrue);
  });

  test('a normal save keeps its date', () {
    FileDates dates = FileDates();
    DateTime compiled = DateTime.now();
    dates.compiled(now: compiled);
    DateTime saved = compiled.add(const Duration(seconds: 1));
    file.setLastModifiedSync(saved);
    expect(dates.renew(file), isTrue);
    expect(file.lastModifiedSync(), saved);

    // while a compile runs, its start is not known
    dates.compiling();
    expect(dates.renew(file), isTrue);
    expect(file.lastModifiedSync(), isNot(saved));
  });

  test('a deleted file is a change', () {
    file.deleteSync();
    expect(FileDates().renew(file), isTrue);
  });
}
