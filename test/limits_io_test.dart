@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group('extract maxSize', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('limits'));
    tearDown(() => dir.deleteSync(recursive: true));

    final archive = Archive()
      ..add(ArchiveFile.bytes('a', Uint8List(1000)))
      ..add(ArchiveFile.bytes('b', Uint8List(1000)));

    for (final ext in ['.tar.gz', '.zip']) {
      test(ext, () async {
        final bytes = ext == '.zip'
            ? ZipEncoder().encodeBytes(archive)
            : GZipEncoder().encodeBytes(TarEncoder().encodeBytes(archive));
        final path = p.join(dir.path, 'in$ext');
        File(path).writeAsBytesSync(bytes);

        await extractFileToDisk(path, p.join(dir.path, 'ok'), maxSize: 2000);
        expect(File(p.join(dir.path, 'ok', 'b')).lengthSync(), equals(1000));

        await expectLater(
            extractFileToDisk(path, p.join(dir.path, 'over'), maxSize: 1999),
            throwsA(isA<ArchiveLimitException>()));
        expect(File(p.join(dir.path, 'over', 'b')).existsSync(), isFalse);
      });
    }

    test('extractArchiveToDisk', () async {
      await extractArchiveToDisk(archive, p.join(dir.path, 'ok'),
          maxSize: 2000);
      await expectLater(
          extractArchiveToDisk(archive, p.join(dir.path, 'over'),
              maxSize: 1999),
          throwsA(isA<ArchiveLimitException>()));
      expect(
          () => extractArchiveToDiskSync(archive, p.join(dir.path, 'sync'),
              maxSize: 1999),
          throwsA(isA<ArchiveLimitException>()));
    });

    // A zip64 size over 2^63 reads as negative, and lowered the total
    test('a negative size makes no room', () async {
      final zip = ZipEncoder().encodeBytes(archive);
      final view = ByteData.sublistView(zip);
      var at = 0;
      while (view.getUint32(at, Endian.little) != 0x02014b50) {
        at++;
      }
      final extraAt = at + 46 + view.getUint16(at + 28, Endian.little);
      view.setUint32(at + 24, 0xffffffff, Endian.little);
      view.setUint16(
          at + 30, view.getUint16(at + 30, Endian.little) + 12, Endian.little);
      final end = zip.length - 22;
      view.setUint32(end + 12, view.getUint32(end + 12, Endian.little) + 12,
          Endian.little);
      final path = p.join(dir.path, 'in.zip');
      File(path).writeAsBytesSync([
        ...zip.sublist(0, extraAt),
        1, 0, 8, 0, 0, 0, 0, 0, 0, 0, 0, 0xc0, //
        ...zip.sublist(extraAt),
      ]);

      final entry =
          ZipDecoder().decodeBytes(File(path).readAsBytesSync()).first;
      expect(entry.size, isNegative);
      expect(entry.readBytes(), isEmpty);
      await expectLater(
          extractFileToDisk(path, p.join(dir.path, 'out'), maxSize: 10),
          throwsA(isA<ArchiveLimitException>()));
      expect(File(p.join(dir.path, 'out', 'b')).existsSync(), isFalse);
    });
  });
}
