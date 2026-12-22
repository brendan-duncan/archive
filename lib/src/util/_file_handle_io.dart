import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'abstract_file_handle.dart';
import 'file_access.dart';

// A 100 MB read on a Pixel 8 Pro held 200 MB in one piece, 172 MB in pieces of
// 4 MB and 134 MB in pieces of 1 MB, which were also the fastest of the pieces
const _maxRead = 1024 * 1024;

// Writing 4 GB on a Pixel 8 Pro held up another isolate for more than 24 ms 20
// times with writes of 1 MB and 8 times with 64 KB, in the same total time
const _maxWrite = 64 * 1024;

class FileHandle extends AbstractFileHandle {
  final File _source;
  RandomAccessFile? _file;
  int _position;
  int _length;

  FileHandle(String path, {FileAccess mode = FileAccess.read})
      : this.fromFile(File(path), mode: mode);

  /// Opens [file] itself rather than its path, so a [File] that is not on the
  /// disk, such as one of a `MemoryFileSystem`, can be used. Not available on
  /// the web.
  FileHandle.fromFile(File file, {FileAccess mode = FileAccess.read})
      : _source = file,
        _position = 0,
        _length = 0,
        super() {
    if (mode != FileAccess.closed) {
      open(mode: mode);
    }
  }

  /// Reads from [file], which is already open. The handle takes it over, and
  /// closes it when it is closed itself. Not available on the web.
  FileHandle.fromRandomAccessFile(RandomAccessFile file)
      : this._opened(
            File(file.path), file, file.positionSync(), file.lengthSync());

  FileHandle._opened(this._source, this._file, this._position, this._length);

  /// Opens the file at [path] for reading without blocking the isolate.
  static Future<FileHandle> openAsync(String path) async {
    final source = File(path);
    final file = await source.open();
    try {
      return FileHandle._opened(source, file, 0, await file.length());
    } catch (_) {
      await file.close();
      rethrow;
    }
  }

  @override
  bool open({FileAccess mode = FileAccess.read}) {
    if (_file != null) {
      return true;
    }
    if (mode == FileAccess.closed) {
      return false;
    }
    final fileMode = mode == FileAccess.read ? FileMode.read : FileMode.write;
    final fp = _source;
    if (mode == FileAccess.write) {
      fp.createSync(recursive: true);
    }
    _file = fp.openSync(mode: fileMode);
    _length = _file?.lengthSync() ?? 0;
    _position = 0;
    return _file != null;
  }

  String get path => _source.path;

  @override
  int get position => _position;

  @override
  set position(int p) {
    if (_file == null || p == _position) {
      return;
    }
    _position = p;
    _file!.setPositionSync(p);
  }

  @override
  int get length => _length;

  @override
  bool get isOpen => _file != null;

  @override
  Future<void> close() async {
    if (_file == null) {
      return;
    }
    final fp = _file;
    _file = null;
    _position = 0;
    await fp!.close();
  }

  @override
  void closeSync() {
    if (_file == null) {
      return;
    }
    final fp = _file;
    _file = null;
    _position = 0;
    fp!.closeSync();
  }

  @override
  int readInto(Uint8List buffer, [int? length]) {
    if (_file == null) {
      open();
    }
    // readIntoSync holds on to the buffer for the whole system call, and until
    // it returns no isolate of the group can stop for a garbage collection,
    // a Flutter UI isolate included. readSync reads into memory of its own.
    // In pieces, since a file read whole in one call was held twice
    final want = length ?? buffer.length;
    var total = 0;
    while (total < want) {
      final size = min(want - total, _maxRead);
      final bytes = _file!.readSync(size);
      buffer.setRange(total, total + bytes.length, bytes);
      total += bytes.length;
      _position += bytes.length;
      if (bytes.length < size) {
        break;
      }
    }
    return total;
  }

  @override
  void writeFromSync(List<int> buffer, [int start = 0, int? end]) {
    if (_file == null) {
      open();
    }
    // writeFromSync holds on to the buffer as readIntoSync does, and dart:io has
    // no write that does not. In pieces a garbage collection waits for one of
    // them at most, not for the whole buffer
    end ??= buffer.length;
    RangeError.checkValidRange(start, end, buffer.length);
    while (start < end) {
      final to = min(start + _maxWrite, end);
      _file!.writeFromSync(buffer, start, to);
      _position += to - start;
      start = to;
    }
  }
}
