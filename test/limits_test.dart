import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:test/test.dart';

// A small input can decode to far more than it is: deflate reaches about
// 1000:1 and zstd 32000:1. These check the limits a caller can set on it.

final data = Uint8List(100000);

void expectLimit(Uint8List Function(int max) decode) {
  expect(decode(data.length), equals(data));
  expect(() => decode(data.length - 1), throwsA(isA<ArchiveException>()));
}

void expectStreamLimit(bool Function(OutputStream output, int max) decode) {
  final output = OutputMemoryStream();
  expect(decode(output, data.length), isTrue);
  expect(output.getBytes(), equals(data));
  expect(() => decode(OutputMemoryStream(), data.length - 1),
      throwsA(isA<ArchiveException>()));
}

// Rewrites the uncompressed size that the local and central headers of the
// only entry in [zip] give, leaving its data alone.
Uint8List withDeclaredSize(Uint8List zip, int size) {
  final bytes = Uint8List.fromList(zip);
  final view = ByteData.sublistView(bytes);
  for (var i = 0; i + 4 <= bytes.length; i++) {
    final signature = view.getUint32(i, Endian.little);
    if (signature == 0x04034b50) {
      view.setUint32(i + 22, size, Endian.little);
    } else if (signature == 0x02014b50) {
      view.setUint32(i + 24, size, Endian.little);
    }
  }
  return bytes;
}

void main() {
  group('maxOutputSize', () {
    test('gzip', () {
      final gz = GZipEncoder().encodeBytes(data);
      expectLimit((max) => GZipDecoder().decodeBytes(gz, maxOutputSize: max));
      expectStreamLimit((output, max) => GZipDecoder()
          .decodeStream(InputMemoryStream(gz), output, maxOutputSize: max));
    });

    test('zlib', () {
      final z = ZLibEncoder().encodeBytes(data);
      expectLimit((max) => ZLibDecoder().decodeBytes(z, maxOutputSize: max));
      expectStreamLimit((output, max) => ZLibDecoder()
          .decodeStream(InputMemoryStream(z), output, maxOutputSize: max));
    });

    test('bzip2', () {
      final bz = BZip2Encoder().encodeBytes(data);
      expectLimit((max) => BZip2Decoder().decodeBytes(bz, maxOutputSize: max));
      expectStreamLimit((output, max) => BZip2Decoder()
          .decodeStream(InputMemoryStream(bz), output, maxOutputSize: max));
    });

    test('zstd', () {
      final zst = ZstdEncoder().encodeBytes(data);
      expectLimit((max) => ZstdDecoder().decodeBytes(zst, maxOutputSize: max));
      expectStreamLimit((output, max) => ZstdDecoder()
          .decodeStream(InputMemoryStream(zst), output, maxOutputSize: max));
    });

    test('xz', () {
      final xz = XZEncoder().encodeBytes(data);
      expectLimit((max) => XZDecoder().decodeBytes(xz, maxOutputSize: max));
      expectStreamLimit((output, max) => XZDecoder()
          .decodeStream(InputMemoryStream(xz), output, maxOutputSize: max));
    });

    test('rejects a negative limit', () {
      expect(() => ZstdDecoder().decodeBytes(Uint8List(0), maxOutputSize: -1),
          throwsArgumentError);
    });
  });

  group('xz maxDictionarySize', () {
    final xz = XZEncoder().encodeBytes(data);

    test('refuses a block declaring a larger dictionary', () {
      expect(XZDecoder().decodeBytes(xz), equals(data));
      final strict = XZDecoder(maxDictionarySize: 0);
      expect(
          () =>
              strict.decodeStream(InputMemoryStream(xz), OutputMemoryStream()),
          throwsA(isA<ArchiveLimitException>()));
      expect(() => strict.decodeBytes(xz, throwOnError: true),
          throwsA(isA<ArchiveLimitException>()));
    });

    test('rejects a negative limit', () {
      expect(() => XZDecoder(maxDictionarySize: -1), throwsArgumentError);
    });
  });

  group('zip entries', () {
    final archive = Archive()..add(ArchiveFile.bytes('zeros', data));

    for (final level in [0, 6]) {
      test('decode no further than their declared size, level $level', () {
        final zip = ZipEncoder().encodeBytes(archive, level: level);
        final honest = ZipDecoder().decodeBytes(zip);
        expect(honest[0].readBytes(), equals(data));

        final lying = ZipDecoder()
            .decodeBytes(withDeclaredSize(zip, 1000), throwOnError: true);
        expect(lying[0].size, equals(1000));
        expect(() => lying[0].readBytes(), throwsA(isA<ArchiveException>()));
        expect(() => lying[0].writeContent(OutputMemoryStream()),
            throwsA(isA<ArchiveException>()));

        final quiet = ZipDecoder().decodeBytes(withDeclaredSize(zip, 1000));
        expect(
            () => quiet[0].readBytes(), throwsA(isA<ArchiveLimitException>()));
        expect(() => quiet[0].writeContent(OutputMemoryStream()),
            throwsA(isA<ArchiveLimitException>()));
      });
    }
  });

  // Built by hand: ZipEncoder writes neither LZMA nor a false size
  Uint8List zip(List<int> data,
      {required int method, required int size, int crc = 0, int mode = 0}) {
    final local = ByteData(31)
      ..setUint32(0, 0x04034b50, Endian.little)
      ..setUint16(8, method, Endian.little)
      ..setUint32(14, crc, Endian.little)
      ..setUint32(18, data.length, Endian.little)
      ..setUint32(22, size, Endian.little)
      ..setUint16(26, 1, Endian.little)
      ..setUint8(30, 0x61);
    final central = ByteData(47)
      ..setUint32(0, 0x02014b50, Endian.little)
      ..setUint16(4, 3 << 8, Endian.little)
      ..setUint16(10, method, Endian.little)
      ..setUint32(16, crc, Endian.little)
      ..setUint32(20, data.length, Endian.little)
      ..setUint32(24, size, Endian.little)
      ..setUint16(28, 1, Endian.little)
      ..setUint32(38, mode << 16, Endian.little)
      ..setUint8(46, 0x61);
    final end = ByteData(22)
      ..setUint32(0, 0x06054b50, Endian.little)
      ..setUint16(8, 1, Endian.little)
      ..setUint16(10, 1, Endian.little)
      ..setUint32(12, 47, Endian.little)
      ..setUint32(16, 31 + data.length, Endian.little);
    return Uint8List.fromList([
      ...local.buffer.asUint8List(),
      ...data,
      ...central.buffer.asUint8List(),
      ...end.buffer.asUint8List(),
    ]);
  }

  // The target is read while decoding, before a caller can check its size
  test('zip link target is limited', () {
    Uint8List link(int size, [int? declared]) => zip(List.filled(size, 0x62),
        method: 0, size: declared ?? size, mode: 0xa1ff);
    expect(ZipDecoder().decodeBytes(link(4096)).first.symbolicLink,
        hasLength(4096));
    for (final bytes in [link(70000), link(70000, 1), link(1, 70000)]) {
      expect(() => ZipDecoder().decodeBytes(bytes),
          throwsA(isA<ArchiveLimitException>()));
    }
  });

  // Entries can all use the same data, so each being small isn't enough
  test('zip link targets are limited together', () {
    Uint8List links(int count, [int? declared]) {
      const size = 65536;
      final one = zip(List.filled(size, 0x62),
          method: 0, size: declared ?? size, mode: 0xa1ff);
      final end = one.length - 22;
      final central = one.sublist(end - 47, end);
      final bytes = BytesBuilder()..add(one.sublist(0, end - 47));
      for (var i = 0; i < count; i++) {
        bytes.add(central);
      }
      final view = ByteData.sublistView(one, end)
        ..setUint16(8, count, Endian.little)
        ..setUint16(10, count, Endian.little)
        ..setUint32(12, 47 * count, Endian.little);
      bytes.add(Uint8List.sublistView(view));
      return bytes.takeBytes();
    }

    expect(ZipDecoder().decodeBytes(links(256)).first.symbolicLink,
        hasLength(65536));
    for (final bytes in [links(257), links(257, 1)]) {
      expect(() => ZipDecoder().decodeBytes(bytes),
          throwsA(isA<ArchiveLimitException>()));
    }
  });

  test('zip LZMA dictionary is limited', () {
    const data = [
      0,
      52,
      25,
      73,
      238,
      141,
      233,
      79,
      127,
      53,
      197,
      163,
      255,
      255,
      120,
      164,
      0,
      0
    ];
    List<int> lzma(int dictionaryMb) => [
          9,
          4,
          5,
          0,
          93,
          0,
          0,
          dictionaryMb << 4 & 0xff,
          dictionaryMb >> 4,
          ...data
        ];
    Uint8List? read(int dictionaryMb, int size) => ZipDecoder()
        .decodeBytes(zip(lzma(dictionaryMb), method: 14, size: size))
        .first
        .readBytes();
    // The dictionary never holds more than the entry
    expect(String.fromCharCodes(read(1024, 17)!), 'hello hello hello');
    expect(() => read(1024, 300 << 20), throwsA(isA<ArchiveLimitException>()));
  });

  // Each header is within the limit, but the maps add up
  test('tar sparse maps of several pax headers are limited', () {
    final record = Uint8List(TarFile.maxMetadataSize);
    const start = '${TarFile.maxMetadataSize} GNU.sparse.map=';
    record.setAll(0, start.codeUnits);
    for (var i = start.length; i < record.length; i++) {
      record[i] = (i - start.length).isEven ? 0x31 : 0x2c;
    }
    record[record.length - 1] = 0x0a;
    Uint8List tar(int headers) {
      final output = OutputMemoryStream();
      for (var i = 0; i < headers; i++) {
        (TarFile()
              ..filename = 'x'
              ..typeFlag = TarFile.exHeader
              ..fileSize = record.length
              ..contentBytes = record)
            .write(output);
      }
      (TarFile()..filename = 'a').write(output);
      output.writeBytes(Uint8List(1024));
      return output.getBytes();
    }

    TarDecoder().decodeBytes(tar(1));
    expect(() => TarDecoder().decodeBytes(tar(2)),
        throwsA(isA<ArchiveLimitException>()));
  });
}
