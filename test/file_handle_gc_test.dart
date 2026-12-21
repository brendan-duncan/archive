@TestOn('vm')
library;

import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:test/test.dart';

import '_test_util.dart';

// How long the source holds the read: a slow disk, a network drive or an
// antivirus scan does the same to a read from a file.
const _delay = Duration(seconds: 2);

// Starts a writer that connects at once and writes one byte after [_delay],
// and returns the path to read from: a FIFO on POSIX, a named pipe on Windows.
Future<(String, Process)> _slowSource() async {
  final name = 'archive_gc_$pid';
  final ms = _delay.inMilliseconds;
  if (Platform.isWindows) {
    final writer = await Process.start('powershell', [
      '-NoProfile',
      '-Command',
      '\$s = New-Object System.IO.Pipes.NamedPipeServerStream("$name", '
          '[System.IO.Pipes.PipeDirection]::Out); '
          '\$s.WaitForConnection(); Start-Sleep -Milliseconds $ms; '
          '\$s.WriteByte(1); \$s.Flush(); \$s.Dispose()',
    ]);
    return ('\\\\?\\pipe\\$name', writer);
  }
  final path = '$testOutputPath/$name.fifo';
  File(path).parent.createSync(recursive: true);
  if (File(path).existsSync()) {
    File(path).deleteSync();
  }
  final made = await Process.run('mkfifo', [path]);
  if (made.exitCode != 0) {
    throw StateError('mkfifo failed: ${made.stderr}');
  }
  final writer = await Process.start('sh', [
    '-c',
    'exec 3>"\$0"; sleep ${ms / 1000}; printf x >&3',
    path,
  ]);
  return (path, writer);
}

void _read(List<Object> args) {
  final path = args[0] as String;
  final done = args[1] as SendPort;
  FileHandle? handle;
  // The named pipe exists only once the writer process has started.
  for (var tries = 0; handle == null; tries++) {
    try {
      handle = FileHandle(path);
    } on FileSystemException {
      if (tries > 500) {
        rethrow;
      }
      sleep(const Duration(milliseconds: 20));
    }
  }
  handle.readInto(Uint8List(1));
  handle.closeSync();
  done.send(null);
}

void main() {
  test('readInto lets the other isolates collect garbage while it waits',
      () async {
    final (path, writer) = await _slowSource();
    final done = ReceivePort();
    var finished = false;
    done.listen((_) => finished = true);
    await Isolate.spawn(_read, [path, done.sendPort]);

    // A garbage collection stops every isolate of the group at a safepoint.
    // Allocating here needs one, so the longest pause between two turns of
    // this loop shows how long the reader kept the group from stopping.
    var longest = Duration.zero;
    final watch = Stopwatch()..start();
    var last = watch.elapsed;
    var keep = <Object>[];
    while (!finished) {
      for (var i = 0; i < 2000; i++) {
        keep.add(List<int>.filled(64, i));
      }
      if (keep.length > 200000) {
        keep = <Object>[];
      }
      final now = watch.elapsed;
      if (now - last > longest) {
        longest = now - last;
      }
      last = now;
      await Future<void>.delayed(Duration.zero);
    }
    done.close();
    await writer.exitCode;

    expect(longest, lessThan(_delay ~/ 2));
  }, timeout: const Timeout(Duration(seconds: 60)));
}
