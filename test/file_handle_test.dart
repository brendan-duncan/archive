@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:test/test.dart';

import '_test_util.dart';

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
