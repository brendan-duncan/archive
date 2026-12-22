import 'dart:typed_data';

import '../../util/input_stream.dart';
import '../../util/output_stream.dart';
import '_zlib_encoder_base.dart';
import '_zlib_encoder_web.dart';

class ZLibEncoderWeb extends ZLibEncoderBase {
  /// A preset dictionary, or null for none: bytes that are likely to occur in the
  /// data, the likeliest at its end. It makes small inputs smaller. Decoding
  /// needs the same dictionary.
  final List<int>? dictionary;

  const ZLibEncoderWeb({this.dictionary});

  @override
  Uint8List encodeBytes(List<int> data,
          {int? level, int? windowBits, bool raw = false}) =>
      zlibEncoderFor(dictionary)
          .encodeBytes(data, level: level, windowBits: windowBits, raw: raw);

  @override
  void encodeStream(InputStream input, OutputStream output,
          {int? level, int? windowBits, bool raw = false}) =>
      zlibEncoderFor(dictionary).encodeStream(input, output,
          level: level, windowBits: windowBits, raw: raw);
}
