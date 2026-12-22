@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:test/test.dart';

import '_test_util.dart';

/// A file that fails on any synchronous call before `raf.allowSync` is set.
class _AsyncOnlyFile implements File {
  final File _data;
  _AsyncOnlyRaf? raf;

  _AsyncOnlyFile(this._data);

  @override
  String get path => _data.path;

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async =>
      raf = _AsyncOnlyRaf(await _data.open(mode: mode));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _AsyncOnlyRaf implements RandomAccessFile {
  final RandomAccessFile _data;
  bool allowSync = false;
  bool closed = false;

  _AsyncOnlyRaf(this._data);

  void _sync() {
    if (!allowSync) {
      throw StateError('synchronous call');
    }
  }

  @override
  Future<int> length() => _data.length();

  @override
  void setPositionSync(int position) {
    _sync();
    _data.setPositionSync(position);
  }

  @override
  Uint8List readSync(int count) {
    _sync();
    return _data.readSync(count);
  }

  @override
  Future<void> close() {
    closed = true;
    return _data.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final testData = Uint8List(120);
  for (var i = 0; i < testData.length; ++i) {
    testData[i] = i;
  }
  final testPath = '$testOutputPath/test_123.bin';
  File(testPath)
    ..createSync(recursive: true)
    ..writeAsBytesSync(testData);

  group('FileHandle', () {
    test('open', () async {
      final fh = FileHandle(testPath);
      expect(fh.isOpen, true);
      await fh.close();
      expect(fh.isOpen, false);
    });

    test('openAsync makes no synchronous call until the first read', () async {
      final file = _AsyncOnlyFile(File(testPath));
      final input = await IOOverrides.runZoned(
          () => InputFileStream.openAsync(testPath,
              byteOrder: ByteOrder.bigEndian, bufferSize: 16),
          createFile: (_) => file);
      expect(input.length, testData.length);
      expect(() => input.readByte(), throwsStateError);
      file.raf!.allowSync = true;
      input.reset();
      expect(input.readUint16(), 0x0001);
      expect(input.readBytes(50).toUint8List(), testData.sublist(2, 52));
      expect(input.toUint8List(), testData.sublist(52));
      await input.close();
      expect(file.raf!.closed, isTrue);
    });

    test('openAsync of a missing file fails its future', () async {
      await expectLater(InputFileStream.openAsync('$testOutputPath/missing'),
          throwsA(isA<FileSystemException>()));
    });

    test('openAsync decodes a zip and an empty file', () async {
      final dir = Directory.systemTemp.createTempSync('archive-async-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final zip = File('${dir.path}/a.zip')
        ..writeAsBytesSync(ZipEncoder()
            .encodeBytes(Archive()..add(ArchiveFile.bytes('a', testData))));
      final input = await InputFileStream.openAsync(zip.path);
      final archive = ZipDecoder().decodeStream(input, verify: true);
      expect(archive.single.content, testData);
      await input.close();

      final empty = File('${dir.path}/empty')..createSync();
      final none = await InputFileStream.openAsync(empty.path);
      expect(none.isEOS, isTrue);
      expect(none.readByte(), 0);
      expect(none.toUint8List(), isEmpty);
      await none.close();
    });

    test('fromFile reads the file', () async {
      final input =
          InputFileStream.withFileHandle(FileHandle.fromFile(File(testPath)));
      expect(input.toUint8List(), testData);
      await input.close();
    });

    test('fromRandomAccessFile reads an open file and closes it', () async {
      final raf = await File(testPath).open();
      // The handle must not take the file to be at its start
      await raf.setPosition(30);
      final handle = FileHandle.fromRandomAccessFile(raf);
      expect(handle.position, 30);
      final input = InputFileStream.withFileHandle(handle);
      expect(input.toUint8List(), testData);
      await input.close();
      expect(handle.isOpen, isFalse);
      expect(raf.lengthSync, throwsA(isA<FileSystemException>()));
    });

    test('length', () async {
      final fh = FileHandle(testPath);
      expect(fh.length, testData.length);
    });

    test('position', () async {
      final fh = FileHandle(testPath);
      fh.position = 10;
      expect(fh.position, equals(10));
      fh.position = fh.length - 10;
      expect(fh.position, equals(110));
    });

    test('reads and writes longer than one piece', () {
      final dir = Directory.systemTemp.createTempSync('archive-handle-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/large.bin';
      final data = Uint8List((5 << 20) ~/ 2 + 7);
      for (var i = 0; i < data.length; i++) {
        data[i] = (i * 31 + (i >> 9)) & 0xff;
      }

      final out = FileHandle(path, mode: FileAccess.write);
      out.writeFromSync(data, 3, 200000);
      expect(out.position, 199997);
      out.writeFromSync(data, 200000);
      expect(out.position, data.length - 3);
      out.writeFromSync(data, 5, 5);
      expect(
          () => out.writeFromSync(data, 5, data.length + 1), throwsRangeError);
      expect(out.position, data.length - 3);
      out.closeSync();
      expect(File(path).readAsBytesSync(), Uint8List.sublistView(data, 3));

      // Longer than the file, so the last piece is short
      final buffer = Uint8List(data.length + 10);
      final input = FileHandle(path);
      expect(input.readInto(buffer), data.length - 3);
      expect(input.position, data.length - 3);
      expect(Uint8List.sublistView(buffer, 0, data.length - 3),
          Uint8List.sublistView(data, 3));
      expect(input.readInto(buffer), 0);
      input.closeSync();
    });

    test('readInto', () async {
      final fh = FileHandle(testPath);
      final bytes = Uint8List(10);
      fh.readInto(bytes);
      for (var i = 0; i < 10; ++i) {
        expect(bytes[i], equals(i));
      }
    });
  });
}
