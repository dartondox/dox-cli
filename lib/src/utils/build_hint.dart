import 'dart:io';

/// True when a build_runner runs for the app in [root], for example the
/// watch of `dox serve`. It holds a lock on a file while it runs.
bool isBuildRunnerRunning({String root = '.'}) {
  File lock = File('$root/.dart_tool/build/lock/build_runner.lock');
  if (!lock.existsSync()) return false;
  RandomAccessFile file;
  try {
    file = lock.openSync(mode: FileMode.append);
  } on FileSystemException {
    // not known: the caller then prints the normal hint
    return false;
  }
  try {
    file.lockSync(FileLock.exclusive);
    file.unlockSync();
    return false;
  } on FileSystemException {
    return true;
  } finally {
    file.closeSync();
  }
}

/// Prints how to get the generated code, so build_runner can [result]. A
/// second build stops a running watch, so then it does not ask for one.
void printBuildHint(String result, {String root = '.'}) {
  if (isBuildRunnerRunning(root: root)) {
    print(
      'build_runner runs now. A watch (`dox serve`) will $result, so do not '
      'start a second build.',
    );
  } else {
    print('Run `dox build_runner:build` to $result.');
  }
}
