import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../util/_file_handle_io.dart';
import '../util/abstract_file_handle.dart';
import '../util/file_access.dart';
import 'archive_part_paths.dart';

/// Writes to `path.001`, `path.002` and so on, [partSize] bytes to each.
class PartFileWriter extends AbstractFileHandle {
  final String path;
  final int partSize;
  FileHandle? _part;
  int _count = 0;
  int _inPart = 0;
  int _length = 0;

  PartFileWriter(this.path, this.partSize) {
    if (partSize < 1) {
      throw ArgumentError.value(partSize, 'partSize', 'Must be positive');
    }
    _next();
  }

  void _next() {
    _part?.closeSync();
    _part =
        FileHandle(numberedPartPath(path, ++_count), mode: FileAccess.write);
    _inPart = 0;
  }

  /// Deletes the parts written, for an archive that failed.
  void deleteSync() {
    for (var i = 1; i <= _count; i++) {
      File(numberedPartPath(path, i)).deleteSync();
    }
  }

  // Parts are found by their names, so those left from a longer archive at the
  // same path would be read as the end of this one
  void _deleteStale() {
    for (var i = _count + 1;; i++) {
      final stale = File(numberedPartPath(path, i));
      if (!stale.existsSync()) {
        return;
      }
      stale.deleteSync();
    }
  }

  @override
  int get position => _length;

  @override
  set position(int p) {
    if (p != _length) {
      throw UnsupportedError('A split archive is only written to its end');
    }
  }

  @override
  int get length => _length;

  @override
  bool get isOpen => _part != null;

  @override
  Future<void> close() async {
    final part = _part;
    if (part == null) {
      return;
    }
    _part = null;
    await part.close();
    _deleteStale();
  }

  @override
  void closeSync() {
    final part = _part;
    if (part == null) {
      return;
    }
    _part = null;
    part.closeSync();
    _deleteStale();
  }

  @override
  int readInto(Uint8List buffer, [int? length]) =>
      throw UnsupportedError('A split archive cannot be read while written');

  @override
  void writeFromSync(List<int> buffer, [int start = 0, int? end]) {
    end = RangeError.checkValidRange(start, end, buffer.length);
    while (start < end) {
      if (_inPart == partSize) {
        _next();
      }
      final to = min(start + partSize - _inPart, end);
      _part!.writeFromSync(buffer, start, to);
      _inPart += to - start;
      _length += to - start;
      start = to;
    }
  }
}
