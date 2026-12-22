import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:test/test.dart';

import '_test_util.dart';

void main() async {
  final buffer = Uint8List(10000);
  for (var i = 0; i < buffer.length; ++i) {
    buffer[i] = i % 256;
  }

  group('ZLib', () {
    test('multiblock', () async {
      final compressedData = [
        ...ZLibEncoder().encodeBytes([1, 2, 3]),
        ...ZLibEncoder().encodeBytes([4, 5, 6])
      ];
      final decodedData =
          ZLibDecoderWeb().decodeBytes(compressedData, verify: true);
      compareBytes(decodedData, [1, 2, 3]);
    });

    test('encode/decode', () async {
      final compressed = const ZLibEncoder().encodeBytes(buffer);
      final decompressed =
          const ZLibDecoder().decodeBytes(compressed, verify: true);
      expect(decompressed.length, equals(buffer.length));
      for (var i = 0; i < buffer.length; ++i) {
        expect(decompressed[i], equals(buffer[i]));
      }
    });

    test('encodeStream', testOn: 'vm', () async {
      {
        final outStream = OutputFileStream('$testOutputPath/zlib_stream.zlib')
          ..open();
        final inStream = InputMemoryStream(buffer);
        const ZLibEncoder().encodeStream(inStream, outStream);
      }

      {
        final inStream = InputFileStream('$testOutputPath/zlib_stream.zlib')
          ..open();
        final outStream = OutputMemoryStream();
        ZLibDecoder().decodeStream(inStream, outStream);
        final decoded = outStream.getBytes();

        expect(decoded.length, equals(buffer.length));
        for (var i = 0; i < buffer.length; ++i) {
          expect(decoded[i], equals(buffer[i]));
        }
      }
    });

    group('dictionary', () {
      final random = Random(1);
      Uint8List bytes(int length) =>
          Uint8List.fromList(List.generate(length, (_) => random.nextInt(256)));
      // Longer than the window, so only its end may be used
      final long = bytes(40000);
      final dictionaries = {
        'text': Uint8List.fromList('{"id":,"name":"","active":true}'.codeUnits),
        'one byte': Uint8List.fromList([7]),
        '32 KB': Uint8List.sublistView(long, 0, 32768),
        'long': long,
      };
      Map<String, Uint8List> inputs(Uint8List d) => {
            'empty': Uint8List(0),
            'one byte': Uint8List.fromList([1]),
            'the dictionary': d,
            'its start and end': Uint8List.fromList([
              ...d.take(3000),
              ...d.skip(max(0, d.length - 3000)),
              ...d.skip(max(0, d.length - 100)),
              1,
              2
            ]),
            // The window slides, and a decoder drains its output
            'large': Uint8List.fromList([
              ...d.skip(max(0, d.length - 500)),
              for (var i = 0; i < 6; i++) ...long,
              ...Uint8List(1200000),
              ...d,
            ]),
          };
      int firstDifference(Uint8List a, Uint8List b) {
        final length = min(a.length, b.length);
        for (var i = 0; i < length; i++) {
          if (a[i] != b[i]) {
            return i;
          }
        }
        return a.length == b.length ? -1 : length;
      }

      Uint8List pull(InputStream input) {
        final out = BytesBuilder();
        while (!input.isEOS) {
          out.add(input.readBytes(5000).toUint8List());
        }
        return out.takeBytes();
      }

      for (final MapEntry(key: name, value: d) in dictionaries.entries) {
        test(name, () {
          final encoders = {
            'platform': (List<int> data, int level, int bits) =>
                ZLibEncoder(dictionary: d)
                    .encodeBytes(data, level: level, windowBits: bits),
            'dart': (List<int> data, int level, int bits) =>
                ZLibEncoderWeb(dictionary: d)
                    .encodeBytes(data, level: level, windowBits: bits),
          };
          for (final MapEntry(key: what, value: data) in inputs(d).entries) {
            for (final MapEntry(key: by, value: encode) in encoders.entries) {
              for (final (level, bits) in [(0, 15), (1, 15), (6, 15), (6, 9)]) {
                final reason = '$what by $by at $level, window $bits';
                final packed = encode(data, level, bits);
                expect(packed[1] & 0x20, 0x20, reason: reason);
                expect(ByteData.sublistView(packed).getUint32(2), getAdler32(d),
                    reason: reason);
                final raw = Uint8List.sublistView(packed, 6, packed.length - 4);
                // Both kinds of output, and lazily
                final results = [
                  ZLibDecoder(dictionary: d).decodeBytes(packed, verify: true),
                  ZLibDecoderWeb(dictionary: d)
                      .decodeBytes(packed, verify: true),
                  ZLibDecoder(dictionary: d)
                      .decodeBytes(raw, raw: true, throwOnError: true),
                  Inflate(raw, dictionary: d).getBytes(),
                  pull(ZLibDecoder(dictionary: d)
                      .decodeLazy(InputMemoryStream(packed), verify: true)),
                  pull(ZLibDecoderWeb(dictionary: d)
                      .decodeLazy(InputMemoryStream(packed), verify: true)),
                  pull(ZLibDecoder(dictionary: d)
                      .decodeLazy(InputMemoryStream(raw), raw: true)),
                ];
                for (final decoder in [
                  (InputStream i, OutputStream o) => ZLibDecoder(dictionary: d)
                      .decodeStream(i, o, verify: true),
                  (InputStream i, OutputStream o) =>
                      ZLibDecoderWeb(dictionary: d)
                          .decodeStream(i, o, verify: true),
                ]) {
                  // Bytes already in the output are not part of the history
                  final output = OutputMemoryStream()..writeBytes([9, 9, 9]);
                  expect(decoder(InputMemoryStream(packed), output), isTrue);
                  results.add(output.getBytes().sublist(3));
                }
                for (final result in results) {
                  // Not expect on the lists, which takes seconds for 1.4 MB
                  expect(firstDifference(result, data), -1, reason: reason);
                }
              }
            }
          }
        });
      }

      test('makes a small input smaller', () {
        final d = dictionaries['text']!;
        final data = '{"id":12,"name":"ab","active":true}'.codeUnits;
        for (final (plain, primed) in [
          (
            ZLibEncoder().encodeBytes(data),
            ZLibEncoder(dictionary: d).encodeBytes(data)
          ),
          (
            ZLibEncoderWeb().encodeBytes(data),
            ZLibEncoderWeb(dictionary: d).encodeBytes(data)
          ),
        ]) {
          expect(primed.length, lessThan(plain.length));
        }
      });

      test('missing or wrong is reported as damage', () {
        final d = dictionaries['text']!;
        final data = Uint8List.fromList([...d, 1, 2, 3]);
        final packed = ZLibEncoderWeb(dictionary: d).encodeBytes(data);
        final needs = throwsA(isA<ArchiveException>().having(
            (e) => e.message, 'message', contains('preset dictionary')));
        for (final other in [
          null,
          <int>[],
          [...d, 1]
        ]) {
          for (final (bytes, stream, lazy) in [
            (
              ZLibDecoder(dictionary: other).decodeBytes,
              ZLibDecoder(dictionary: other).decodeStream,
              ZLibDecoder(dictionary: other).decodeLazy
            ),
            (
              ZLibDecoderWeb(dictionary: other).decodeBytes,
              ZLibDecoderWeb(dictionary: other).decodeStream,
              ZLibDecoderWeb(dictionary: other).decodeLazy
            ),
          ]) {
            expect(bytes(packed), isEmpty);
            expect(() => bytes(packed, throwOnError: true), needs);
            expect(stream(InputMemoryStream(packed), OutputMemoryStream()),
                isFalse);
            expect(() => lazy(InputMemoryStream(packed)).readByte(), needs);
          }
        }
        for (var cut = 0; cut < packed.length; cut++) {
          final part = Uint8List.sublistView(packed, 0, cut);
          expect(
              () => ZLibDecoderWeb(dictionary: d)
                  .decodeBytes(part, throwOnError: true),
              throwsA(isA<ArchiveException>()));
          expect(() => ZLibDecoder(dictionary: d).decodeBytes(part),
              returnsNormally);
        }
      });

      test('is not used for a zlib stream without one', () {
        final d = dictionaries['text']!;
        final packed = ZLibEncoder().encodeBytes(buffer);
        expect(ZLibDecoder(dictionary: d).decodeBytes(packed, verify: true),
            buffer);
        expect(ZLibDecoderWeb(dictionary: d).decodeBytes(packed, verify: true),
            buffer);
        expect(ZLibEncoder(dictionary: []).encodeBytes(buffer), packed);
        // One byte back from the start of the data, where there is nothing
        final damaged = [0x78, 0x9c, 0x03, 0x02, 0, 0, 0, 0, 1];
        expect(
            () => ZLibDecoderWeb(dictionary: d)
                .decodeBytes(damaged, throwOnError: true),
            throwsA(isA<ArchiveException>()));
      });
    });

    test('small decodeBytes result is not view of larger output buffer',
        testOn: 'vm', () {
      final data = [1, 2, 3, 4, 5];
      for (final raw in [false, true]) {
        final packed = raw
            ? Deflate(data).getBytes()
            : const ZLibEncoder().encodeBytes(data);
        for (final (verify, throwOnError) in [
          (false, false),
          (false, true),
          (true, false)
        ]) {
          final out = ZLibDecoder().decodeBytes(packed,
              raw: raw, verify: verify, throwOnError: throwOnError);
          expect(out, data);
          expect(out.buffer.lengthInBytes, data.length,
              reason: 'raw $raw, verify $verify, throwOnError $throwOnError');
        }
      }
    });
  });
}
