import 'dart:typed_data';

import '../../util/adler32.dart';
import '../../util/archive_exception.dart';
import '../../util/input_stream.dart';
import '../../util/output_memory_stream.dart';
import '../../util/output_stream.dart';

/// A buffer to inflate [compressed] bytes into when the size they inflate to
/// is not known. Under 8 KB of input it starts at four times the input, which
/// holds most text without growing, where the 32 KB default for each of 20000
/// entries of 200 bytes took 139 ms to inflate them, not 77 ms
OutputMemoryStream inflateBuffer(int compressed) =>
    OutputMemoryStream(size: inflateBufferSize(compressed));

/// The size [inflateBuffer] starts at, or null for the default
int? inflateBufferSize(int compressed) =>
    compressed >= 0 && compressed < OutputMemoryStream.defaultBufferSize ~/ 4
        ? (compressed < 16 ? 64 : compressed * 4)
        : null;

/// Throws unless [dictionary] is the one a zlib header asks for, by the
/// Adler-32 in [id]
void checkZlibDictionary(int id, List<int>? dictionary) {
  if (dictionary == null || dictionary.isEmpty) {
    throw ArchiveException('zlib stream needs a preset dictionary');
  }
  if (getAdler32(dictionary) != id) {
    throw ArchiveException('zlib stream needs another preset dictionary');
  }
}

/// As [checkZlibDictionary], for the [head] of a zlib stream. Does nothing if
/// that has no whole header with a dictionary id.
void checkZlibHeadDictionary(Uint8List head, List<int>? dictionary) {
  if (head.length >= 6 &&
      head[0] & 0xf == 8 &&
      head[1] & 0x20 != 0 &&
      (head[0] * 256 + head[1]) % 31 == 0) {
    checkZlibDictionary(
        ByteData.sublistView(head).getUint32(2, Endian.big), dictionary);
  }
}

abstract class ZLibDecoderBase {
  const ZLibDecoderBase();

  Uint8List decodeBytes(List<int> bytes,
      {bool verify = false, bool raw = false, bool? throwOnError});

  bool decodeStream(InputStream input, OutputStream output,
      {bool verify = false, bool raw = false, bool? throwOnError});

  InputStream decodeLazy(InputStream input,
      {bool verify = false, bool raw = false});
}
