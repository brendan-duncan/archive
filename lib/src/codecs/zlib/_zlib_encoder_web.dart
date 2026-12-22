import 'dart:typed_data';

import '../../util/adler32.dart';
import '../../util/byte_order.dart';
import '../../util/input_memory_stream.dart';
import '../../util/input_stream.dart';
import '../../util/output_memory_stream.dart';
import '../../util/output_stream.dart';
import '_zlib_encoder_base.dart';
import 'deflate.dart';

const platformZLibEncoder = _ZLibEncoder();

ZLibEncoderBase zlibEncoderFor(List<int>? dictionary) =>
    dictionary == null || dictionary.isEmpty
        ? platformZLibEncoder
        : _ZLibEncoder(dictionary);

class _ZLibEncoder extends ZLibEncoderBase {
  static const _deflate = 8;

  final List<int>? _dictionary;

  const _ZLibEncoder([this._dictionary]);

  Uint8List encodeBytes(List<int> bytes,
      {int? level, int? windowBits, bool raw = false}) {
    final output = OutputMemoryStream(
        size: deflateBufferSize(bytes.length), byteOrder: ByteOrder.bigEndian);
    encodeStream(InputMemoryStream(bytes), output,
        level: level, windowBits: windowBits, raw: raw);
    return output.getBytes();
  }

  void encodeStream(InputStream input, OutputStream output,
      {int? level, int? windowBits, bool raw = false}) {
    // A raw stream is bytes only, so it never reaches a multi-byte write and
    // has no reason to touch the byte order of [output]
    if (raw) {
      Deflate.stream(input,
          level: level ?? 6,
          windowBits: windowBits ?? 15,
          output: output,
          inputSize: deflateInputSize(input),
          dictionary: _dictionary);
      return;
    }
    // [output] may be part way through a format of
    // its own: zip deflates straight into the archive and writes its next
    // header little-endian behind this
    final held = output.byteOrder;
    output.byteOrder = ByteOrder.bigEndian;
    try {
      _zlibStream(input, output, level, windowBits);
    } finally {
      output.byteOrder = held;
    }
  }

  void _zlibStream(
      InputStream input, OutputStream output, int? level, int? windowBits) {
    final wb = windowBits == 8 ? 9 : windowBits ?? 15;

    // Compression Method and Flags
    const cm = _deflate;
    final cinfo = wb - 8; //2^(7+8) = 32768 window size

    final cmf = (cinfo << 4) | cm;
    output.writeByte(cmf);

    // 0x01, (00 0 00001) (FLG)
    // bits 0 to 4  FCHECK  (check bits for CMF and FLG)
    // bit  5       FDICT   (preset dictionary)
    // bits 6 to 7  FLEVEL  (compression level)
    // FCHECK is set such that (cmf * 256 + flag) must be a multiple of 31.
    final dictionary = _dictionary;
    final fdict = dictionary == null ? 0 : 1;
    const flevel = 0;
    var flag = ((flevel & 0x3) << 7) | ((fdict & 0x1) << 5);
    var fcheck = 0;
    final cmf256 = cmf * 256;
    while ((cmf256 + (flag | fcheck)) % 31 != 0) {
      fcheck++;
    }
    flag |= fcheck;
    output.writeByte(flag);
    if (dictionary != null) {
      output.writeUint32(getAdler32(dictionary));
    }

    final startPos = input.position;
    final adler32 = getAdler32Stream(input);

    input.setPosition(startPos);

    Deflate.stream(input,
        level: level ?? 6,
        windowBits: windowBits ?? 15,
        output: output,
        inputSize: deflateInputSize(input),
        dictionary: _dictionary);

    output
      ..writeUint32(adler32)
      ..flush();
  }
}
