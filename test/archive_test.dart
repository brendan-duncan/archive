import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:test/test.dart';

void main() {
  test('CompressionType keeps the indexes of 4.5.1', () {
    expect(CompressionType.values.map((t) => t.name),
        ['none', 'deflate', 'bzip2', 'zstd', 'lzma', 'xz']);
  });

  group('archive', () {
    test('replace existing file', () {
      final archive = Archive();
      archive.addFile(ArchiveFile.bytes("a", Uint8List.fromList([0])));
      archive.addFile(ArchiveFile.bytes("b", Uint8List.fromList([1])));
      archive.addFile(ArchiveFile.bytes("c", Uint8List.fromList([2])));

      archive.addFile(ArchiveFile.bytes("b", Uint8List.fromList([3])));

      archive.addFile(
          ArchiveFile.bytes("陳大文_1_test.png", Uint8List.fromList([4])));

      expect(archive.length, 4);
      expect(archive[0].name, "a");
      expect(archive[1].name, "b");
      expect(archive[2].name, "c");
      expect(archive[3].name, "陳大文_1_test.png");

      expect(archive[0].getContent()!.readByte(), 0);
      expect(archive[1].getContent()!.readByte(), 3);
      expect(archive[2].getContent()!.readByte(), 2);
      expect(archive[3].getContent()!.readByte(), 4);
    });

    test('clear', () {
      final archive = Archive();
      archive.addFile(ArchiveFile.bytes("a", Uint8List.fromList([0])));
      archive.addFile(ArchiveFile.bytes("b", Uint8List.fromList([1])));
      archive.addFile(ArchiveFile.bytes("c", Uint8List.fromList([2])));
      archive.clearSync();
      expect(archive.length, 0);
    });

    test('remove file', () {
      final archive = Archive();
      final file1 = ArchiveFile.bytes("a", Uint8List.fromList([0]));
      final file2 = ArchiveFile.bytes("b", Uint8List.fromList([1]));
      archive.addFile(file1);
      archive.addFile(file2);
      expect(archive.length, 2);
      archive.removeFile(file1);
      expect(archive.length, 1);
      expect(archive[0].name, "b");
      expect(archive[0].getContent()!.readByte(), 1);
      archive.removeFile(file2);
      expect(archive.length, 0);
    });

    test('remove file at index', () {
      final archive = Archive();
      archive.addFile(ArchiveFile.bytes("a", Uint8List.fromList([0])));
      archive.addFile(ArchiveFile.bytes("b", Uint8List.fromList([1])));
      archive.removeAt(0);
      expect(archive.length, 1);
      expect(archive[0].name, "b");
      expect(archive[0].getContent()!.readByte(), 1);
      archive.removeAt(0);
      expect(archive.length, 0);
    });

    test('modify file at index', () {
      final archive = Archive();
      archive.addFile(ArchiveFile.string('a.txt', 'a'));
      archive.addFile(ArchiveFile.string('c.txt', 'c'));

      archive.modifyAtIndex(0, ArchiveFile.string('b.txt', 'b'));
      expect(archive.find('b.txt'), same(archive[0]));
      expect(archive.find('a.txt'), isNull);

      // A file with the old name is a new entry, not a replacement of b.txt
      archive.addFile(ArchiveFile.string('a.txt', 'new a'));
      expect(archive.map((f) => f.name), ['b.txt', 'c.txt', 'a.txt']);

      archive.removeFile(archive[0]);
      expect(archive.map((f) => f.name), ['c.txt', 'a.txt']);
    });

    test('symlink defaults', () {
      final link = ArchiveFile.symlink('link', 'target.txt');
      // 0777 permissions, stored uncompressed, target path as content:
      // the defaults a symlink entry is encoded with.
      expect(link.mode, 0x1ff);
      expect(link.compression, CompressionType.none);
      expect(link.size, 'target.txt'.length);
      expect(link.content, 'target.txt'.codeUnits);

      final archive = Archive()
        ..add(ArchiveFile.string('target.txt', 'hello'))
        ..add(link);
      final zipLink = ZipDecoder()
          .decodeBytes(ZipEncoder().encodeBytes(archive))
          .findFile('link')!;
      expect(zipLink.isSymbolicLink, isTrue);
      expect(zipLink.symbolicLink, 'target.txt');
      expect(zipLink.mode, 0xa1ff);
      expect(zipLink.compression, CompressionType.none);
      final tarLink = TarDecoder()
          .decodeBytes(TarEncoder().encodeBytes(archive))
          .findFile('link')!;
      expect(tarLink.isSymbolicLink, isTrue);
      expect(tarLink.symbolicLink, 'target.txt');
      expect(tarLink.mode, 0x1ff);
    });

    test('symlink content follows a changed target', () {
      final link = ArchiveFile.symlink('link', 'a')
        ..symbolicLink = 'longer/café';
      expect(link.size, 12);
      expect(utf8.decode(link.content), 'longer/café');
      expect(utf8.decode(link.rawContent!.readBytes()), 'longer/café');

      link.symbolicLink = null;
      expect(link.isSymbolicLink, isFalse);
      expect(link.size, 0);
      expect(link.content, isEmpty);

      // The target of any other entry does not replace its content
      final file = ArchiveFile.string('file', 'hello')..symbolicLink = 'a';
      expect(file.size, 5);
      expect(utf8.decode(file.content), 'hello');
    });
  });
}
