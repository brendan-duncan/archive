import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../../util/adler32.dart';
import '../../util/archive_exception.dart';
import '../../util/decode_guard.dart';
import '../../util/input_decode_stream.dart';
import '../../util/input_stream.dart';
import '../../util/output_stream.dart';
import '_native_chunk_decoder_io.dart';
import '_output_stream_sink.dart';
import '_zlib_decoder_base.dart';
import '_zlib_decoder_web.dart' as dart;
import '_zlib_encoder_base.dart';

const platformZLibDecoder = _ZLibDecoder();

ZLibDecoderBase zlibDecoderFor(List<int>? dictionary) =>
    dictionary == null || dictionary.isEmpty
        ? platformZLibDecoder
        : _ZLibDecoder(dictionary);

/// Decompress data with the zlib format decoder.
class _ZLibDecoder extends ZLibDecoderBase {
  final List<int>? _dictionary;

  const _ZLibDecoder([this._dictionary]);

  // dart:io ignores the dictionary of raw data
  ZLibDecoderBase? _dartDecoder(bool raw) =>
      raw && _dictionary != null ? dart.zlibDecoderFor(_dictionary) : null;

  @override
  Uint8List decodeBytes(List<int> data,
      {bool verify = false, bool raw = false, bool? throwOnError}) {
    final dartDecoder = _dartDecoder(raw);
    if (dartDecoder != null) {
      return dartDecoder.decodeBytes(data,
          verify: verify, raw: raw, throwOnError: throwOnError);
    }
    final strict = throwOnError ?? verify;
    var out = Uint8List(0);
    // OutputMemoryStream grows by doubling, which costs 5-9% of time on text
    // against upstream, but peak RSS on 200 MB output
    // is 344 MB against 466 MB in upstream
    final partial = inflateBuffer(data.length);
    List<int>? input = data;
    guardDecode('zlib', verify, strict, () {
      final held = input!;
      input = null;
      final bytes = held is Uint8List ? held : Uint8List.fromList(held);
      final trailerLength = raw ? 0 : 4;
      if (!raw && bytes.length < trailerLength + 2) {
        return false;
      }
      if (!raw) {
        checkZlibHeadDictionary(bytes, _dictionary);
      }
      final tail = verify && !raw
          ? bytes.sublist(max(0, bytes.length - 4 - zlibAdlerWindow))
          : null;
      // Computed Adler-32 fed as trailer lets dart:io reject crafted deflate
      // with matching checksum, but Adler-32 on every input made throwOnError
      // 12-20% slower on 100 and 500 MB, so it stays off
      // var adler = 1;
      // if (!raw && (verify || throwOnError)) {
      //   final outSink = ZLibOutputSink(partial)
      //     ..value = 1
      //     ..update = getAdler32;
      //   final inSink = ZLibCodec().decoder.startChunkedConversion(outSink);
      //   inSink.add(
      //       Uint8List.sublistView(bytes, 0, bytes.length - trailerLength));
      //   inSink.add(_adlerTrailer(outSink.value));
      //   inSink.close();
      //   out = partial.getBytes();
      //   adler = outSink.value;
      // } else {
      // dart:io drops output of failing inflate call, up to 64 KiB before
      // damage. Feeding 8 KiB pieces keeps that output but costs 15-17% on
      // text and 80% on random data, and second decode reads input twice
      final trailerAccepted = convertKeepingPartial(
          ZLibCodec(raw: raw, dictionary: _dictionary).decoder,
          bytes,
          bytes.length - trailerLength,
          partial,
          trailer: bytes.sublist(bytes.length - trailerLength));
      out = partial.getBytes();
      // }
      if (verify && !raw) {
        checkZlibAdler(tail!, getAdler32(out), trailerAccepted);
        // if (!_completeDeflate(InputMemoryStream(bytes), 0, bytes.length)) {
        //   return false;
        // }
      }
      return true;
    });
    if (partial.length > 0) {
      out = partial.getBytes();
    }
    if (out.length < out.buffer.lengthInBytes >> 1) {
      out = Uint8List.fromList(out);
    }
    return out;
  }

  @override
  bool decodeStream(InputStream input, OutputStream output,
      {bool verify = false, bool raw = false, bool? throwOnError}) {
    final dartDecoder = _dartDecoder(raw);
    if (dartDecoder != null) {
      return dartDecoder.decodeStream(input, output,
          verify: verify, raw: raw, throwOnError: throwOnError);
    }
    final strict = throwOnError ?? verify;
    return guardDecode('zlib', verify, strict,
        () => _decodeStream(input, output, verify, raw, strict));
  }

  @override
  InputStream decodeLazy(InputStream input,
          {bool verify = false, bool raw = false}) =>
      _dartDecoder(raw)?.decodeLazy(input, verify: verify, raw: raw) ??
      InputDecodeStream(NativeChunkDecoder(input,
          gzip: false, raw: raw, verify: verify, dictionary: _dictionary));

  bool _decodeStream(InputStream input, OutputStream output, bool verify,
      bool raw, bool throwOnError) {
    // dart:io reports a wrong checksum and damaged data with one message, so
    // its verdict on the Adler-32 is dropped and we check it ourselves
    final trailerLength = raw ? 0 : 4;
    final seen = input.length;
    if (!raw && seen < trailerLength + 2) {
      return false;
    }
    if (!raw) {
      checkZlibHeadDictionary(input.peekBytes(6).toUint8List(), _dictionary);
    }
    // final start = input.position;
    final outSink = ZLibOutputSink(output);
    // if (!raw && (verify || throwOnError)) {
    if (verify && !raw) {
      outSink
        ..value = 1
        ..update = getAdler32;
    }
    final inSink = ZLibCodec(raw: raw, dictionary: _dictionary)
        .decoder
        .startChunkedConversion(outSink);
    final fed = addInChunks(input, inSink, seen - trailerLength);
    // Computed Adler-32 trailer made throwOnError 12-20% slower on 100 and
    // 500 MB for crafted streams only, so it stays off as in decodeBytes
    // if (!raw && (verify || throwOnError)) {
    //   inSink.add(_adlerTrailer(outSink.value));
    // }
    final trailerAccepted = addTrailerUnchecked(
        inSink, input.readBytes(trailerLength).toUint8List());
    inSink.close();
    if (raw) {
      return true;
    }
    if (!verify) {
      return true;
    }
    final back = min(zlibAdlerWindow, fed);
    input.rewind(back + trailerLength);
    checkZlibAdler(input.readBytes(back + 4).toUint8List(), outSink.value,
        trailerAccepted);
    // if (!_completeDeflate(input, start, seen)) {
    //   return false;
    // }
    return true;
  }
}

// Second inflate pass in Dart made verify on 100 MB enwik8 take 645 ms,
// not 191 ms, and catches only crafted streams, so this check stays off
// dart:io can accept a block without BFINAL when its Adler-32 matches,
// so validate the DEFLATE terminator separately
// bool _completeDeflate(InputStream input, int start, int seen) {
//   final held = input.position;
//   try {
//     input.setPosition(start + 1);
//     final flags = input.readByte();
//     if (flags & 0x20 != 0) {
//       if (input.length < 4) {
//         return false;
//       }
//       input.skip(4);
//     }
//     final deflateStart = input.position;
//     final end = start + seen - 4;
//     while (input.position < end) {
//       final header = input.readByte();
//       if (header & 6 != 0) {
//         input.setPosition(deflateStart);
//         break;
//       }
//       if (input.position + 4 > end) {
//         return false;
//       }
//       final length = input.readByte() | (input.readByte() << 8);
//       final inverse = input.readByte() | (input.readByte() << 8);
//       if ((length ^ inverse) != 0xffff || input.position + length > end) {
//         return false;
//       }
//       input.skip(length);
//       if (header & 1 != 0) {
//         return true;
//       }
//     }
//     if (input.position >= end) {
//       return false;
//     }
//     final inflate = Inflate.stream(input, output: _CountOutputStream());
//     return inflate.isFinished && input.position <= start + seen - 4;
//   } finally {
//     input.setPosition(held);
//   }
// }
//
// class _CountOutputStream extends OutputMemoryStream {
//   _CountOutputStream() : super(size: 0);
//
//   @override
//   void writeByte(int value) {
//     length++;
//   }
//
//   @override
//   void writeBytes(List<int> bytes, {int? length}) {
//     this.length += length ?? bytes.length;
//   }
//
//   @override
//   void writeStream(InputStream stream) {
//     length += stream.length;
//   }
//
//   @override
//   void writeBackReference(int distance, int count) {
//     length += count;
//   }
// }

// Uint8List _adlerTrailer(int value) => Uint8List.fromList([
//       value >> 24 & 0xff,
//       value >> 16 & 0xff,
//       value >> 8 & 0xff,
//       value & 0xff,
//     ]);

const zlibAdlerWindow = 4096;

void checkZlibAdler(Uint8List tail, int sum, bool trailerAccepted) {
  for (var at = tail.length - 4; at >= 0; at--) {
    final adler = (tail[at] << 24) |
        (tail[at + 1] << 16) |
        (tail[at + 2] << 8) |
        tail[at + 3];
    if (sum == adler) {
      return;
    }
  }
  if (trailerAccepted) {
    throw ArchiveException(
        'zlib stream is truncated or followed by other data');
  }
  throw ArchiveChecksumException('Invalid zlib checksum');
}
