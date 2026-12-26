import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Splits [zip], which has no zip64 records or data descriptors, into the
/// `.z01`, ..., `.zip` of APPNOTE 8.5: the first part starts with a signature,
/// offsets count from the start of a part, and headers are not cut.
List<Uint8List> splitZip(Uint8List zip, int partSize, {bool zip64 = false}) {
  final view = ByteData.sublistView(zip);
  int u16(int at) => view.getUint16(at, Endian.little);
  int u32(int at) => view.getUint32(at, Endian.little);
  var end = zip.length - 22;
  while (u32(end) != 0x06054b50) {
    end--;
  }
  final count = u16(end + 10);
  final directory = u32(end + 16);

  final parts = <BytesBuilder>[BytesBuilder()];
  void putWhole(List<int> bytes) {
    if (parts.last.length + bytes.length > partSize) {
      parts.add(BytesBuilder());
    }
    parts.last.add(bytes);
  }

  void putCut(Uint8List bytes) {
    var at = 0;
    while (at < bytes.length) {
      if (parts.last.length == partSize) {
        parts.add(BytesBuilder());
      }
      final to = min(bytes.length, at + partSize - parts.last.length);
      parts.last.add(Uint8List.sublistView(bytes, at, to));
      at = to;
    }
  }

  putWhole([0x50, 0x4b, 7, 8]);
  final central = <Uint8List>[];
  var at = directory;
  for (var i = 0; i < count; i++) {
    final size = 46 + u16(at + 28) + u16(at + 30) + u16(at + 32);
    final header = Uint8List.fromList(zip.sublist(at, at + size));
    final local = u32(at + 42);
    final data = local + 30 + u16(local + 26) + u16(local + 28);
    putWhole(zip.sublist(local, data));
    ByteData.sublistView(header)
      ..setUint16(34, parts.length - 1, Endian.little)
      ..setUint32(42, parts.last.length - (data - local), Endian.little);
    putCut(Uint8List.sublistView(zip, data, data + u32(at + 20)));
    central.add(header);
    at += size;
  }

  var startDisk = -1;
  var startOffset = 0;
  final perDisk = <int, int>{};
  for (final header in central) {
    putWhole(header);
    final disk = parts.length - 1;
    perDisk[disk] = (perDisk[disk] ?? 0) + 1;
    if (startDisk < 0) {
      startDisk = disk;
      startOffset = parts.last.length - header.length;
    }
  }
  final size = end - directory;
  if (zip64) {
    final record = Uint8List(56);
    putWhole(record);
    final disk = parts.length - 1;
    final recordOffset = parts.last.length - 56;
    ByteData.sublistView(record)
      ..setUint32(0, 0x06064b50, Endian.little)
      ..setUint32(4, 44, Endian.little)
      ..setUint16(12, 45, Endian.little)
      ..setUint16(14, 45, Endian.little)
      ..setUint32(16, disk, Endian.little)
      ..setUint32(20, startDisk, Endian.little)
      ..setUint32(24, perDisk[disk] ?? 0, Endian.little)
      ..setUint32(32, count, Endian.little)
      ..setUint32(40, size, Endian.little)
      ..setUint32(48, startOffset, Endian.little);
    // The builder copied the record while it was still empty
    final last = parts.last.takeBytes()..setAll(recordOffset, record);
    parts.last.add(last);
    final locator = ByteData(20)
      ..setUint32(0, 0x07064b50, Endian.little)
      ..setUint32(4, disk, Endian.little)
      ..setUint32(8, recordOffset, Endian.little)
      ..setUint32(16, parts.length, Endian.little);
    putWhole(locator.buffer.asUint8List());
  }
  final eocd = Uint8List.fromList(zip.sublist(end));
  if (parts.last.length + eocd.length > partSize) {
    parts.add(BytesBuilder());
  }
  final disk = parts.length - 1;
  ByteData.sublistView(eocd)
    ..setUint16(4, disk, Endian.little)
    ..setUint16(6, startDisk, Endian.little)
    ..setUint16(8, perDisk[disk] ?? 0, Endian.little)
    ..setUint32(16, zip64 ? 0xffffffff : startOffset, Endian.little);
  putWhole(eocd);
  return [for (final part in parts) part.takeBytes()];
}

String partName(String base, int index, int count) => index == count - 1
    ? '$base.zip'
    : '$base.z${'${index + 1}'.padLeft(2, '0')}';

void main() {
  final random = Random(3);
  Uint8List bytes(int length) =>
      Uint8List.fromList(List.generate(length, (_) => random.nextInt(256)));
  final contents = {
    'dir/large.bin': bytes(9000),
    'text.txt': Uint8List.fromList(List.filled(5000, 65)),
    'empty.txt': Uint8List(0),
    'stored.bin': bytes(3000),
    'last.txt': Uint8List.fromList('the end'.codeUnits),
  };
  Uint8List zipOf({String? password}) =>
      ZipEncoder(password: password).encodeBytes(Archive()
        ..comment = 'a comment'
        ..addAll([
          for (final MapEntry(:key, :value) in contents.entries)
            ArchiveFile.bytes(key, value)
              ..compression = key == 'stored.bin' ? CompressionType.none : null
        ]));

  void expectContents(Archive archive) {
    expect(archive.map((f) => f.name), contents.keys);
    for (final file in archive) {
      expect(file.readBytes(), contents[file.name], reason: file.name);
    }
  }

  InputFileStream joined(List<Uint8List> parts) =>
      InputFileStream.withFileHandle(MultiPartFileHandle([
        for (final part in parts)
          RamFileHandle.fromRamFileData(RamFileData.fromBytes(part))
      ]));

  test('MultiPartFileHandle reads across parts', () {
    final data = bytes(1000);
    final cuts = [0, 0, 1, 10, 10, 500, 999, 1000, 1000];
    final handle = MultiPartFileHandle([
      for (var i = 1; i < cuts.length; i++)
        RamFileHandle.fromRamFileData(RamFileData.fromBytes(
            Uint8List.fromList(data.sublist(cuts[i - 1], cuts[i]))))
    ]);
    expect(handle.length, 1000);
    expect(handle.partCount, 8);
    expect(handle.partStart(5), 500);
    for (final (at, count) in [
      (0, 1000), (998, 2), (0, 1), (5, 600), (999, 5), (1000, 3), (9, 2) //
    ]) {
      handle.position = at;
      final buffer = Uint8List(count);
      final got = handle.readInto(buffer);
      expect(got, min(count, 1000 - at));
      expect(buffer.sublist(0, got), data.sublist(at, at + got));
      expect(handle.position, at + got);
    }
    expect(() => handle.writeFromSync([1]), throwsUnsupportedError);
  });

  group('split zip', () {
    for (final (name, password, zip64) in [
      ('plain', null, false),
      ('zip64', null, true),
      ('encrypted', 'pw', false),
    ]) {
      test(name, testOn: password == null ? null : '!node', () {
        final zip = zipOf(password: password);
        for (final size in [150, 1000, 4096, 9500, 100000]) {
          final parts = splitZip(zip, size, zip64: zip64);
          final archive = ZipDecoder()
              .decodeStream(joined(parts), verify: true, password: password);
          expect(archive.comment, 'a comment');
          expectContents(archive);
        }
      });
    }

    test('cut into pieces', () {
      final zip = zipOf();
      for (final size in [100, 1000, 100000]) {
        expectContents(ZipDecoder().decodeStream(
            joined([
              for (var at = 0; at < zip.length; at += size)
                Uint8List.fromList(zip.sublist(at, min(zip.length, at + size)))
            ]),
            verify: true));
      }
    });

    test('without its other parts does not decode with throwOnError', () {
      final parts = splitZip(zipOf(), 1000);
      expect(
          () => ZipDecoder()
              .decodeBytes(parts.last, throwOnError: true)
              .map((f) => f.readBytes())
              .toList(),
          throwsA(isA<ArchiveException>()));
    });
  });

  group('files', testOn: 'vm', () {
    late Directory dir;
    late String out;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('split_archive');
      out = p.join(dir.path, 'out');
    });
    tearDown(() => dir.deleteSync(recursive: true));

    void expectExtracted() {
      for (final MapEntry(:key, :value) in contents.entries) {
        expect(File(p.join(out, key)).readAsBytesSync(), value, reason: key);
      }
      Directory(out).deleteSync(recursive: true);
    }

    List<String> writeSplit(String name, int size) {
      final parts = splitZip(zipOf(), size);
      return [
        for (var i = 0; i < parts.length; i++)
          (File(p.join(dir.path, partName(name, i, parts.length)))
                ..writeAsBytesSync(parts[i]))
              .path
      ];
    }

    test('extractFileToDisk reads .z01 from any part', () async {
      // 120 gives more than 99 parts, whose names get a third digit
      for (final (name, size) in [('a', 4096), ('b', 120)]) {
        final paths = writeSplit(name, size);
        expect(paths.length, size == 120 ? greaterThan(100) : greaterThan(2));
        for (final path in [paths.last, paths.first, paths[1]]) {
          expect(archivePartPaths(path), paths);
          await extractFileToDisk(path, out, verify: true);
          expectExtracted();
        }
      }
    });

    test('a missing part throws and leaves no file open', () async {
      final paths = writeSplit('a', 4096);
      File(paths[1]).deleteSync();
      await expectLater(extractFileToDisk(paths.last, out),
          throwsA(isA<FileSystemException>()));
      // Windows cannot delete an open file
      File(paths.first).deleteSync();
    });

    test('a whole zip is not joined with parts next to it', () {
      final path = p.join(dir.path, 'a.zip');
      File(path).writeAsBytesSync(zipOf());
      File(p.join(dir.path, 'a.z01')).writeAsBytesSync([1, 2, 3]);
      expect(archivePartPaths(path), [path]);
      for (final other in ['b.zip', 'b.z01', 'b.tar', 'b.zip.001', 'b.001']) {
        final path = p.join(dir.path, other);
        expect(archivePartPaths(path), [path]);
      }
    });

    test('a false part count does not make a long list', () {
      final zip = ZipEncoder().encodeBytes(
          Archive()..add(ArchiveFile.bytes('a', contents['stored.bin']!)));
      final end = zip.length - 22;
      final zip64 = ByteData(76)
        ..setUint32(0, 0x06064b50, Endian.little)
        ..setUint64(4, 44, Endian.little)
        ..setUint32(16, 0xfffffffe, Endian.little)
        ..setUint32(56, 0x07064b50, Endian.little)
        ..setUint64(64, end, Endian.little);
      final path = p.join(dir.path, 'a.zip');
      File(path).writeAsBytesSync([
        ...zip.sublist(0, end),
        ...zip64.buffer.asUint8List(),
        ...zip.sublist(end),
      ]);
      File(p.join(dir.path, 'a.z01')).writeAsBytesSync([1]);
      expect(archivePartPaths(path), [
        for (final z in ['z01', 'z02', 'zip']) p.join(dir.path, 'a.$z')
      ]);
    });

    test('ZipFileEncoder writes parts that are read back', () async {
      final path = p.join(dir.path, 'made', 'a.zip');
      Future<int> write(int partSize) async {
        final encoder = ZipFileEncoder()..create(path, partSize: partSize);
        for (final MapEntry(:key, :value) in contents.entries) {
          encoder.addArchiveFile(ArchiveFile.bytes(key, value));
        }
        await encoder.close();
        final sizes = [
          for (final part in archivePartPaths('$path.001'))
            File(part).lengthSync()
        ];
        expect(sizes.take(sizes.length - 1), everyElement(partSize));
        expect(sizes.last, inInclusiveRange(1, partSize));
        expect(Directory(p.dirname(path)).listSync(), hasLength(sizes.length));
        await extractFileToDisk('$path.001', out, verify: true);
        expectExtracted();
        return sizes.length;
      }

      expect(await write(1000), greaterThan(10));
      final length = [
        for (final part in archivePartPaths('$path.001'))
          File(part).lengthSync()
      ].reduce((a, b) => a + b);
      // Fewer parts than before, whose leftovers must not be read. The last two
      // end exactly where the zip does, which must not add an empty part
      expect(await write(5000), lessThan(10));
      expect(await write(length), 1);
      expect(await write(1 << 20), 1);
      expect(() => ZipFileEncoder().create(path, partSize: 0),
          throwsArgumentError);
    });

    test('zipDirectory writes parts, and deletes them when it fails', () async {
      final source = Directory(p.join(dir.path, 'source'));
      for (final MapEntry(:key, :value) in contents.entries) {
        File(p.join(source.path, key))
          ..createSync(recursive: true)
          ..writeAsBytesSync(value);
      }
      final path = p.join(dir.path, 'made', 'a.zip');
      await ZipFileEncoder()
          .zipDirectory(source, filename: path, partSize: 2000);
      expect(archivePartPaths('$path.002').length, greaterThan(3));
      await extractFileToDisk('$path.002', out, verify: true);
      expectExtracted();

      source.deleteSync(recursive: true);
      await expectLater(
          ZipFileEncoder().zipDirectory(source, filename: path, partSize: 2000),
          throwsA(isA<FileSystemException>()));
      expect(File('$path.001').existsSync(), isFalse);
    });

    test('empty zip and tars in parts', () async {
      final empty = p.join(dir.path, 'empty.zip');
      final encoder = ZipFileEncoder()..create(empty, partSize: 100);
      await encoder.close();
      await extractFileToDisk('$empty.001', out, throwOnError: true);
      expect(Directory(out).listSync(), isEmpty);

      final tar = TarEncoder().encodeBytes(Archive()
        ..addAll([
          for (final MapEntry(:key, :value) in contents.entries)
            ArchiveFile.bytes(key, value)
        ]));
      for (final (name, data) in [
        ('a.tar', tar),
        ('a.tar.gz', GZipEncoder().encodeBytes(tar)),
        ('a.txz', XZEncoder().encodeBytes(tar)),
      ]) {
        final path = p.join(dir.path, name);
        for (var at = 0, i = 1; at < data.length; at += 7000, i++) {
          File('$path.00$i')
              .writeAsBytesSync(data.sublist(at, min(data.length, at + 7000)));
        }
        await extractFileToDisk('$path.001', out, verify: true);
        expectExtracted();
      }
    });
  });
}

extension on Archive {
  void addAll(Iterable<ArchiveFile> files) => files.forEach(add);
}
