import 'dart:typed_data';

import '../../util/input_stream.dart';
import '../../util/output_stream.dart';
import '_zlib_decoder_base.dart';
import '_zlib_decoder_web.dart';

class ZLibDecoderWeb extends ZLibDecoderBase {
  /// The preset dictionary to decode with, or null for none. The header of a
  /// zlib stream tells whether it was compressed with one, and has its Adler-32:
  /// a stream that needs another dictionary is reported as damaged. Raw deflate
  /// data tells neither, so there it is always used and has to be the right one.
  final List<int>? dictionary;

  const ZLibDecoderWeb({this.dictionary});

  @override
  Uint8List decodeBytes(List<int> data,
          {bool verify = false, bool raw = false, bool? throwOnError}) =>
      zlibDecoderFor(dictionary).decodeBytes(data,
          verify: verify, raw: raw, throwOnError: throwOnError);

  @override
  bool decodeStream(InputStream input, OutputStream output,
          {bool verify = false, bool raw = false, bool? throwOnError}) =>
      zlibDecoderFor(dictionary).decodeStream(input, output,
          verify: verify, raw: raw, throwOnError: throwOnError);

  @override
  InputStream decodeLazy(InputStream input,
          {bool verify = false, bool raw = false}) =>
      zlibDecoderFor(dictionary).decodeLazy(input, verify: verify, raw: raw);
}
