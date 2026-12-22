import 'dart:math';
import 'dart:typed_data';

import 'abstract_file_handle.dart';
import 'file_access.dart';

/// Reads several files, the parts of a split archive, as if they were one.
///
/// Give it the parts in order. `ZipDecoder` also uses it to find the entries of
/// a split zip (`.z01`, `.z02`, ..., `.zip`), which are stored by the part they
/// start in. The parts can be of any kind, such as a `RamFileHandle` each on the
/// web.
class MultiPartFileHandle extends AbstractFileHandle {
  final List<AbstractFileHandle> _parts;

  // Where each part starts, and the length of all of them at the end
  final List<int> _starts = [0];
  int _position = 0;
  int _current = 0;

  /// Closing this handle closes [parts].
  MultiPartFileHandle(List<AbstractFileHandle> parts) : _parts = [...parts] {
    open();
    for (final part in _parts) {
      _starts.add(_starts.last + part.length);
    }
  }

  int get partCount => _parts.length;

  /// The offset of the first byte of [part], counted from 0.
  int partStart(int part) => _starts[part];

  @override
  int get position => _position;

  @override
  set position(int p) => _position = p;

  @override
  int get length => _starts.last;

  @override
  bool get isOpen => _parts.every((part) => part.isOpen);

  /// Opens the parts for reading, the only [mode] there is.
  @override
  bool open({FileAccess mode = FileAccess.read}) {
    if (mode == FileAccess.write) {
      throw UnsupportedError('MultiPartFileHandle only reads');
    }
    if (mode == FileAccess.closed) {
      return false;
    }
    for (final part in _parts) {
      if (!part.isOpen) {
        part.open();
      }
    }
    return true;
  }

  @override
  Future<void> close() async {
    _position = 0;
    await Future.wait([for (final part in _parts) part.close()]);
  }

  @override
  void closeSync() {
    _position = 0;
    for (final part in _parts) {
      part.closeSync();
    }
  }

  @override
  int readInto(Uint8List buffer, [int? length]) {
    final want = min(length ?? buffer.length, this.length - _position);
    var total = 0;
    while (total < want) {
      while (_position < _starts[_current]) {
        _current--;
      }
      while (_position >= _starts[_current + 1]) {
        _current++;
      }
      final part = _parts[_current];
      final size = min(want - total, _starts[_current + 1] - _position);
      part.position = _position - _starts[_current];
      final got = part.readInto(
          Uint8List.sublistView(buffer, total, total + size), size);
      if (got <= 0) {
        break;
      }
      total += got;
      _position += got;
    }
    return total;
  }

  @override
  void writeFromSync(List<int> buffer, [int start = 0, int? end]) =>
      throw UnsupportedError('MultiPartFileHandle only reads');
}
