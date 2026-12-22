import 'dart:typed_data';

import '../../util/adler32.dart';
import '../../util/archive_exception.dart';
import '../../util/byte_order.dart';
import '../../util/decode_guard.dart';
import '../../util/input_decode_stream.dart';
import '../../util/input_memory_stream.dart';
import '../../util/input_stream.dart';
import '../../util/output_memory_stream.dart';
import '../../util/output_stream.dart';
import '_inflate_chunk_decoder.dart';
import '_zlib_decoder_base.dart';
import 'inflate.dart';

const platformZLibDecoder = _ZLibDecoder();

ZLibDecoderBase zlibDecoderFor(List<int>? dictionary) =>
    dictionary == null || dictionary.isEmpty
        ? platformZLibDecoder
        : _ZLibDecoder(dictionary);

/// Decompress data with the zlib format decoder.
class _ZLibDecoder extends ZLibDecoderBase {
  static const deflate = 8;

  final List<int>? _dictionary;

  const _ZLibDecoder([this._dictionary]);

  @override
  Uint8List decodeBytes(List<int> data,
      {bool verify = false, bool raw = false, bool? throwOnError}) {
    final output = inflateBuffer(data.length);
    decodeStream(
        InputMemoryStream(data, byteOrder: ByteOrder.bigEndian), output,
        verify: verify, raw: raw, throwOnError: throwOnError);
    return output.getBytes();
  }

  @override
  bool decodeStream(InputStream input, OutputStream output,
      {bool verify = false, bool raw = false, bool? throwOnError}) {
    final strict = throwOnError ?? verify;
    final held = input.byteOrder;
    input.byteOrder = ByteOrder.bigEndian;
    try {
      return guardDecode(
          'zlib', verify, strict, () => _decode(input, output, verify, raw));
    } finally {
      input.byteOrder = held;
    }
  }

  @override
  InputStream decodeLazy(InputStream input,
          {bool verify = false, bool raw = false}) =>
      InputDecodeStream(InflateChunkDecoder(
          input, raw ? InflateFormat.raw : InflateFormat.zlib,
          verify: verify, dictionary: _dictionary));

  bool _decode(InputStream input, OutputStream output, bool verify, bool raw) {
    Uint8List? buffer;

    if (input.isEOS) {
      return false;
    }

    while (!input.isEOS) {
      if (buffer != null) {
        output.writeBytes(buffer);
      }

      /*
       * The zlib format has the following structure:
       * CMF  1 byte
       * FLG 1 byte
       * [DICT_ID 4 bytes]? (if FLAG has FDICT (bit 5) set)
       * <compressed data>
       * ADLER32 4 bytes
       * ----
       * CMF:
       *    bits [0, 3] Compression Method, DEFLATE = 8
       *    bits [4, 7] Compression Info, base-2 logarithm of the LZ77 window
       *                size, minus eight (CINFO=7 indicates a 32K window size).
       * FLG:
       *    bits [0, 4] FCHECK (check bits for CMF and FLG)
       *    bits [5]    FDICT (preset dictionary)
       *    bits [6, 7] FLEVEL (compression level)
       */
      // A zlib stream says whether it was compressed with one, raw data cannot
      var dictionary = raw ? _dictionary : null;
      if (!raw) {
        // Both reads below are unchecked
        if (input.length < 2) {
          return buffer != null;
        }
        final cmf = input.readByte();
        final flg = input.readByte();

        final method = cmf & 0x0f;
        final cinfo = cmf >> 4;

        if (method != deflate) {
          //throw ArchiveException('Only DEFLATE compression supported: $method');
          return buffer != null;
        }
        if (cinfo > 7) {
          return buffer != null;
        }

        final fcheck = flg & 16; // ignore: unused_local_variable
        final fdict = (flg & 32) >> 5;
        final flevel = (flg & 64) >> 6; // ignore: unused_local_variable

        // FCHECK is set such that (cmf * 256 + flag) must be a multiple of 31.
        if (((cmf * 256) + flg) % 31 != 0) {
          //throw ArchiveException('Invalid FCHECK');
          return buffer != null;
        }

        if (fdict != 0) {
          if (input.length < 4) {
            return false;
          }
          checkZlibDictionary(input.readUint32(), _dictionary);
          dictionary = _dictionary;
        }
      }

      // Inflate. An empty buffer in memory is inflated into as it is, where
      // a buffer of the inflate's own was copied into it afterwards: reading
      // 20000 entries of 200 bytes took 261 ms on JS, not 132 ms. Any other
      // output still gets the data once it is whole
      final direct = output is OutputMemoryStream && output.length == 0;
      final inflate = Inflate.stream(input,
          output: direct ? output : null,
          uncompressedSize: input is InputMemoryStream
              ? inflateBufferSize(input.length)
              : null,
          throwOnError: true,
          dictionary: dictionary);
      buffer = inflate.getBytes();
      if (direct) {
        // Already in [output], so there is nothing left to write
        final written = buffer;
        buffer = null;
        if (!inflate.isFinished) {
          return false;
        }
        if (!raw) {
          if (input.length < 4) {
            return false;
          }
          final adler32 = input.readUint32();
          if (verify && adler32 != getAdler32(written)) {
            throw ArchiveChecksumException('Invalid zlib checksum');
          }
        }
        break;
      }
      if (!inflate.isFinished) {
        output.writeBytes(buffer);
        return false;
      }

      // verify adler-32
      if (!raw) {
        if (input.length < 4) {
          output.writeBytes(buffer);
          return false;
        }
        final adler32 = input.readUint32();
        if (verify) {
          final a = getAdler32(buffer);
          if (adler32 != a) {
            output.writeBytes(buffer);
            throw ArchiveChecksumException('Invalid zlib checksum');
          }
        }
      }
      break;
    }

    if (buffer != null) {
      output.writeBytes(buffer);
    }

    return true;
  }
}
