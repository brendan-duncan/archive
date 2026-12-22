import 'dart:typed_data';

import 'abstract_file_handle.dart';
import 'byte_order.dart';
import 'file_buffer.dart';
import 'file_handle.dart';
import 'input_stream.dart';
import 'multi_part_file_handle.dart';
import 'ram_file_handle.dart';

/// Stream in data from a file.
class InputFileStream extends InputStream {
  final FileBuffer _file;
  final int _fileOffset;
  late int _fileSize;
  int _position;

  /// Create an [InputFileStream] with the given [FileBuffer].
  /// [byteOrder] determines if multi-byte values are read in bigEndian or
  /// littleEndian order.
  InputFileStream.withFileBuffer(this._file,
      {super.byteOrder = ByteOrder.littleEndian})
      : _fileOffset = 0,
        _position = 0 {
    _fileSize = _file.length;
  }

  /// Create an [InputFileStream] with the given [AbstractFileHandle].
  /// [byteOrder] determines if multi-byte values are read in bigEndian or
  /// littleEndian order.
  InputFileStream.withFileHandle(AbstractFileHandle fh,
      {super.byteOrder = ByteOrder.littleEndian})
      : _file = FileBuffer(fh, byteOrder: byteOrder),
        _fileOffset = 0,
        _position = 0 {
    _fileSize = _file.length;
  }

  /// Create an [InputFileStream] with the given file system [path\.
  /// A file handle will be created to read from the file at that [path].
  /// [byteOrder] determines if multi-byte values are read in bigEndian or
  /// littleEndian order.
  /// [bufferSize] determines the size of the cache used by the created
  /// [FileBuffer].
  factory InputFileStream(
    String path, {
    ByteOrder byteOrder = ByteOrder.littleEndian,
    int bufferSize = FileBuffer.kDefaultBufferSize,
  }) {
    return InputFileStream.withFileBuffer(
        FileBuffer(FileHandle(path),
            byteOrder: byteOrder, bufferSize: bufferSize),
        byteOrder: byteOrder);
  }

  /// Opens the file at [path] without blocking the isolate, where the
  /// constructor opens it, and reads the start of it, synchronously.
  ///
  /// Only opening is asynchronous: the stream reads synchronously, starting
  /// with the first read from it.
  static Future<InputFileStream> openAsync(
    String path, {
    ByteOrder byteOrder = ByteOrder.littleEndian,
    int bufferSize = FileBuffer.kDefaultBufferSize,
  }) async {
    return InputFileStream.withFileBuffer(
        FileBuffer.lazy(await FileHandle.openAsync(path),
            byteOrder: byteOrder, bufferSize: bufferSize),
        byteOrder: byteOrder);
  }

  /// Reads the files at [paths], the parts of a split archive in order, as if
  /// they were one. `archivePartPaths` in `archive_io.dart` finds them.
  factory InputFileStream.fromParts(
    List<String> paths, {
    ByteOrder byteOrder = ByteOrder.littleEndian,
    int bufferSize = FileBuffer.kDefaultBufferSize,
  }) {
    final parts = <FileHandle>[];
    try {
      for (final path in paths) {
        parts.add(FileHandle(path));
      }
    } catch (_) {
      for (final part in parts) {
        part.closeSync();
      }
      rethrow;
    }
    return InputFileStream.withFileBuffer(
        FileBuffer(MultiPartFileHandle(parts),
            byteOrder: byteOrder, bufferSize: bufferSize),
        byteOrder: byteOrder);
  }

  static Future<InputFileStream> asRamFile(
      Stream<Uint8List> stream, int fileLength,
      {ByteOrder byteOrder = ByteOrder.littleEndian}) async {
    return InputFileStream.withFileBuffer(
        FileBuffer(await RamFileHandle.fromStream(stream, fileLength),
            byteOrder: byteOrder),
        byteOrder: byteOrder);
  }

  /// Create an [InputFileStream] from another [InputFileStream].
  /// If [position] is provided, it is the offset into [other] to start reading,
  /// relative to start of [other]. Otherwise reading starts at start of
  /// [other], not at its current position.
  /// If [length] is provided, it sets the length of this [InputFileStream],
  /// otherwise the remaining bytes in [other] is used.
  /// [bufferSize] determines the size of the cache used by the created
  /// [FileBuffer].
  InputFileStream.fromFileStream(InputFileStream other,
      {int? position, int? length, int? bufferSize})
      : _file = bufferSize != null
            ? new FileBuffer.from(other._file, bufferSize: bufferSize)
            : other._file,
        _fileOffset = other._fileOffset + (position ?? 0),
        _position = 0,
        super(byteOrder: other.byteOrder) {
    // A subset ends where its source does. peekBytes asks past the end of a
    // file, where the buffer still holds earlier bytes. [length] can come
    // straight from a size field in an archive, so it is clamped against the
    // bytes actually available rather than trusted: an over-large value is an
    // over-read or, where a view is built from it, an out-of-range crash.
    final pos = position ?? 0;
    var available = other._fileSize - pos;
    if (available < 0) {
      available = 0;
    }
    _fileSize =
        length == null || length < 0 || length > available ? available : length;
  }

  @override
  bool open() => _file.open();

  @override
  Future<void> close() async {
    await _file.close();
    _position = 0;
    _fileSize = 0;
  }

  @override
  void closeSync() {
    _file.closeSync();
    _position = 0;
    _fileSize = 0;
  }

  @override
  int get length => fileRemaining;

  @override
  int get totalLength => _fileSize;

  @override
  int get position => _position;

  @override
  set position(int v) => setPosition(v);

  @override
  void setPosition(int v) {
    if (v < _position) {
      rewind(_position - v);
    } else if (v > _position) {
      skip(v - _position);
    }
  }

  @override
  bool get isEOS => _position >= _fileSize;

  int get fileRemaining => _fileSize - _position;

  /// The [FileBuffer] this stream reads through.
  ///
  /// Exposed so that a decoder can find the file behind the stream and read
  /// parts of it directly, for instance to hand disjoint ranges to isolates
  /// instead of copying them.
  FileBuffer get fileBuffer => _file;

  /// Offset of this stream's first byte within the underlying file.
  int get fileOffset => _fileOffset;

  /// Total number of bytes this stream covers, whatever the read position.
  int get fileLength => _fileSize;

  @override
  void reset() {
    _position = 0;
  }

  @override
  void skip(int length) {
    _position += length;
  }

  @override
  void rewind([int length = 1]) {
    _position -= length;
    if (_position < 0) {
      _position = 0;
    }
  }

  /// Returns stream over part of this file. Without [position] it starts at
  /// offset 0 of this stream, not at read position as [InputStream.subset]
  /// says, so pass [position] to read from current position
  @override
  InputStream subset({int? position, int? length, int? bufferSize}) {
    return InputFileStream.fromFileStream(this,
        position: position, length: length, bufferSize: bufferSize);
  }

  @override
  int readByte() {
    if (isEOS) {
      return 0;
    }
    final b = _file.readUint8(_fileOffset + _position);
    _position++;
    return b;
  }

  /// Read a 16-bit word from the stream.
  @override
  int readUint16() {
    // A truncated scalar must not advance past the logical stream boundary:
    // malformed archive headers can finish with fewer than 2 bytes.
    if (_fileSize - _position < 2) {
      _position = _fileSize;
      return 0;
    }
    if (byteOrder != _file.byteOrder) {
      return super.readUint16();
    }
    final b = _file.readUint16(_fileOffset + _position);
    _position += 2;
    return b;
  }

  /// Read a 24-bit word from the stream.
  @override
  int readUint24() {
    // A truncated scalar must not advance past the logical stream boundary:
    // malformed archive headers can finish with fewer than 3 bytes.
    if (_fileSize - _position < 3) {
      _position = _fileSize;
      return 0;
    }
    if (byteOrder != _file.byteOrder) {
      return super.readUint24();
    }
    final b = _file.readUint24(_fileOffset + _position);
    _position += 3;
    return b;
  }

  /// Read a 32-bit word from the stream.
  @override
  int readUint32() {
    // A truncated scalar must not advance past the logical stream boundary:
    // malformed archive headers can finish with fewer than 4 bytes.
    if (_fileSize - _position < 4) {
      _position = _fileSize;
      return 0;
    }
    if (byteOrder != _file.byteOrder) {
      return super.readUint32();
    }
    final b = _file.readUint32(_fileOffset + _position);
    _position += 4;
    return b;
  }

  /// Read a 64-bit word form the stream.
  @override
  int readUint64() {
    // A truncated scalar must not advance past the logical stream boundary:
    // malformed archive headers can finish with fewer than 8 bytes.
    if (_fileSize - _position < 8) {
      _position = _fileSize;
      return 0;
    }
    if (byteOrder != _file.byteOrder) {
      return super.readUint64();
    }
    final b = _file.readUint64(_fileOffset + _position);
    _position += 8;
    return b;
  }

  @override
  InputStream readBytes(int count) {
    if (isEOS) {
      return InputFileStream.fromFileStream(this, length: 0);
    }
    // Clamp against the bytes left rather than testing `_position + count >
    // _fileSize`, which overflows for a count near the 64-bit maximum, such as
    // one taken from a crafted archive's size field, and would skip the clamp.
    final available = _fileSize - _position;
    if (count < 0 || count > available) {
      count = available;
    }
    final bytes = InputFileStream.fromFileStream(this,
        position: _position, length: count);
    _position += bytes.length;
    return bytes;
  }

  @override
  int readInto(Uint8List into, int at, int count) {
    final remaining = fileRemaining;
    if (count > remaining) {
      count = remaining;
    }
    if (count <= 0) {
      return 0;
    }
    final got = _file.readInto(_fileOffset + position, into, at, count);
    _position += got;
    return got;
  }

  @override
  Uint8List toUint8List([Uint8List? bytes]) {
    if (isEOS) {
      return Uint8List(0);
    }
    return _file.readBytes(_fileOffset + position, fileRemaining);
  }

  FileBuffer get file => _file;
}
