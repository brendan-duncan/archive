import 'dart:io';
import 'dart:typed_data';

import '../../util/input_stream.dart';
import '../../util/output_stream.dart';
import '_output_stream_sink.dart';
import '_zlib_encoder_base.dart';

const platformZLibEncoder = _ZLibEncoder();

ZLibEncoderBase zlibEncoderFor(List<int>? dictionary) =>
    dictionary == null || dictionary.isEmpty
        ? platformZLibEncoder
        : _ZLibEncoder(dictionary);

class _ZLibEncoder extends ZLibEncoderBase {
  final List<int>? _dictionary;

  const _ZLibEncoder([this._dictionary]);

  Uint8List encodeBytes(List<int> bytes,
          {int? level, int? windowBits, bool raw = false}) =>
      ZLibCodec(
              level: level ?? 6,
              windowBits: windowBits ?? 15,
              raw: raw,
              dictionary: _dictionary)
          .encode(bytes) as Uint8List;

  void encodeStream(InputStream input, OutputStream output,
      {int? level, int? windowBits, bool raw = false}) {
    final inSink =
        startEncode(output, level: level, windowBits: windowBits, raw: raw);

    addInChunks(input, inSink);
    inSink.close();
  }

  Sink<List<int>> startEncode(OutputStream output,
          {int? level, int? windowBits, bool raw = false}) =>
      ZLibCodec(
              level: level ?? 6,
              windowBits: windowBits ?? 15,
              raw: raw,
              dictionary: _dictionary)
          .encoder
          .startChunkedConversion(ZLibOutputSink(output));
}
