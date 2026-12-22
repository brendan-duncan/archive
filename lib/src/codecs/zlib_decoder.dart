import 'dart:typed_data';

import '../util/_limited_output_stream.dart';
import '../util/input_memory_stream.dart';
import '../util/input_stream.dart';
import '../util/output_memory_stream.dart';
import '../util/output_stream.dart';
import 'zlib/_zlib_decoder.dart';

/// Decompress data with the zlib format decoder.
/// The actual decoder used will depend on the platform the code is run on.
/// In a 'dart:io' based platform, like Flutter, the native ZLibCodec will
/// be used to improve performance. On web platforms, a Dart implementation
/// of ZLib will be used, via the [Inflate] class.
/// If you want to force the use of the Dart implementation, you can use the
/// [ZLibDecoderWeb] class.
class ZLibDecoder {
  /// The preset dictionary to decode with, or null for none. The header of a
  /// zlib stream tells whether it was compressed with one, and has its Adler-32:
  /// a stream that needs another dictionary is reported as damaged. Raw deflate
  /// data tells neither, so there it is always used and has to be the right one.
  final List<int>? dictionary;

  const ZLibDecoder({this.dictionary});

  /// Decompress the given [bytes] with the ZLib format.
  ///
  /// If [raw] is true, the input will be considered deflate compressed data
  /// without a zlib header.
  ///
  /// {@macro archive.verify_throw_on_error}
  ///
  /// On dart:io only `verify` finds a cut stream: `ArchiveException`.
  /// Over 4 KB of bytes after the stream also read as a wrong checksum there.
  /// Neither flag finds a cut [raw] stream there: it has no checksum.
  ///
  /// {@macro archive.max_output_size.bytes}
  Uint8List decodeBytes(List<int> bytes,
      {bool verify = false,
      bool raw = false,
      bool? throwOnError,
      int? maxOutputSize}) {
    if (maxOutputSize == null) {
      return zlibDecoderFor(dictionary).decodeBytes(bytes,
          verify: verify, raw: raw, throwOnError: throwOnError);
    }
    // The limit is often the known size, as for a zip entry, and the 32 KB
    // default for each small entry cost a third of the time of reading them
    final output = OutputMemoryStream(
        size: maxOutputSize >= 0 &&
                maxOutputSize < OutputMemoryStream.defaultBufferSize
            ? maxOutputSize
            : null);
    decodeStream(InputMemoryStream(bytes), output,
        verify: verify,
        raw: raw,
        throwOnError: throwOnError,
        maxOutputSize: maxOutputSize);
    return output.getBytes();
  }

  /// Decompress the given [input] with the ZLib format, writing the
  /// decompressed data to the [output] stream.
  ///
  /// If [raw] is true, the input will be considered deflate compressed data
  /// without a zlib header.
  ///
  /// {@macro archive.verify_throw_on_error}
  ///
  /// On dart:io only `verify` finds a cut stream: `ArchiveException`.
  /// Over 4 KB of bytes after the stream also read as a wrong checksum there.
  /// Neither flag finds a cut [raw] stream there: it has no checksum.
  ///
  /// {@macro archive.max_output_size.stream}
  bool decodeStream(InputStream input, OutputStream output,
          {bool verify = false,
          bool raw = false,
          bool? throwOnError,
          int? maxOutputSize}) =>
      decodeLimited(
          output,
          maxOutputSize,
          (output) => zlibDecoderFor(dictionary).decodeStream(input, output,
              verify: verify, raw: raw, throwOnError: throwOnError));

  /// {@macro archive.decode_lazy}
  InputStream decodeLazy(InputStream input,
          {bool verify = false, bool raw = false}) =>
      zlibDecoderFor(dictionary).decodeLazy(input, verify: verify, raw: raw);
}
