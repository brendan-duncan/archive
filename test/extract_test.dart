@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// A ustar header block for an entry called [name] of [size] bytes.
Uint8List tarHeader(String name, int size, String typeFlag) {
  final h = Uint8List(512);
  void put(int off, String s) =>
      h.setRange(off, off + s.length, ascii.encode(s));
  put(0, name);
  put(100, '0000644');
  put(108, '0000000');
  put(116, '0000000');
  put(124, size.toRadixString(8).padLeft(11, '0'));
  put(136, '00000000000');
  put(148, '        ');
  put(156, typeFlag);
  put(257, 'ustar');
  put(263, '00');
  var sum = 0;
  for (final b in h) {
    sum += b;
  }
  put(148, '${sum.toRadixString(8).padLeft(6, '0')}\x00 ');
  return h;
}

List<int> tarBlock(List<int> data) =>
    [...data, ...Uint8List((512 - data.length % 512) % 512)];

void main() {
  late Directory dir;
  late String out;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('extract');
    out = p.join(dir.path, 'out');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  ArchiveFile text(String name, String content) =>
      ArchiveFile.bytes(name, utf8.encode(content));

  group('symbolic links', () {
    test('are not written through, even in a chain', () {
      // Each link checks out on its path alone: a/b/d/../.. is a. On disk
      // a/b/d is a, so a/b/d/e is a/e, which points at out/.., and a/e/x
      // lands beside out.
      final archive = Archive()
        ..add(ArchiveFile.directory('a/b'))
        ..add(ArchiveFile.symlink('a/b/d', '..'))
        ..add(ArchiveFile.symlink('a/b/d/e', '../..'))
        ..add(text('a/e/x', 'escaped'));
      extractArchiveToDiskSync(archive, out);

      expect(File(p.join(dir.path, 'x')).existsSync(), isFalse);
      expect(File(p.join(out, 'a', 'e', 'x')).readAsStringSync(), 'escaped');
      expect(FileSystemEntity.isLinkSync(p.join(out, 'a', 'e')), isFalse);
    });

    test('stay links when later entry runs through them', () {
      final archive = Archive()
        ..add(ArchiveFile.directory('a/b'))
        ..add(ArchiveFile.symlink('a/b/d', '..'))
        ..add(ArchiveFile.symlink('a/b/d/e', '../..'));
      extractArchiveToDiskSync(archive, out);
      expect(FileSystemEntity.isLinkSync(p.join(out, 'a', 'b', 'd')), isTrue);
    });

    test('that resolve outside the output on disk are not made', () {
      // a/b/d/../.. is a on paths alone, and out/.. on disk if the target
      // were made as it is written.
      final archive = Archive()
        ..add(ArchiveFile.directory('a/b'))
        ..add(ArchiveFile.symlink('a/b/d', '..'))
        ..add(ArchiveFile.symlink('f', 'a/b/d/../..'));
      extractArchiveToDiskSync(archive, out);
      expect(FileSystemEntity.isLinkSync(p.join(out, 'a', 'b', 'd')), isTrue);
      if (Platform.isWindows) {
        // Windows drops `..` from link target before it follows a/b/d, so f
        // points at out/a and stays inside output
        expect(Directory(p.join(out, 'f')).resolveSymbolicLinksSync(),
            p.join(Directory(out).resolveSymbolicLinksSync(), 'a'));
        return;
      }
      expect(FileSystemEntity.typeSync(p.join(out, 'f'), followLinks: false),
          FileSystemEntityType.notFound);
    });

    test('over directory on disk do not stop extraction', () async {
      final archive = Archive()
        ..add(text('lib64/a.txt', 'a'))
        ..add(ArchiveFile.symlink('lib', 'lib64'))
        ..add(text('z.txt', 'z'));
      final zip = p.join(dir.path, 'in.zip');
      File(zip).writeAsBytesSync(ZipEncoder().encodeBytes(archive));
      final tar = p.join(dir.path, 'in.tar');
      File(tar).writeAsBytesSync(TarEncoder().encodeBytes(archive));
      for (final extract in <Future<void> Function()>[
        () async => extractArchiveToDiskSync(archive, out),
        () => extractArchiveToDisk(archive, out),
        () => extractFileToDisk(zip, out),
        () => extractFileToDisk(tar, out),
      ]) {
        if (Directory(out).existsSync()) {
          Directory(out).deleteSync(recursive: true);
        }
        File(p.join(out, 'lib', 'old.txt'))
          ..createSync(recursive: true)
          ..writeAsStringSync('old');
        await extract();
        expect(File(p.join(out, 'z.txt')).readAsStringSync(), 'z');
        expect(File(p.join(out, 'lib', 'old.txt')).readAsStringSync(), 'old');
      }
    });

    test('are kept when later file runs through them', () async {
      final archive = Archive()
        ..add(ArchiveFile.directory('a/b'))
        ..add(ArchiveFile.symlink('a/b/d', '..'))
        ..add(text('a/b/d/x.txt', 'x'));
      final zip = p.join(dir.path, 'in.zip');
      File(zip).writeAsBytesSync(ZipEncoder().encodeBytes(archive));
      final tar = p.join(dir.path, 'in.tar');
      File(tar).writeAsBytesSync(TarEncoder().encodeBytes(archive));
      for (final extract in <Future<void> Function()>[
        () async => extractArchiveToDiskSync(archive, out),
        () => extractArchiveToDisk(archive, out),
        () => extractFileToDisk(zip, out),
        () => extractFileToDisk(tar, out),
      ]) {
        if (Directory(out).existsSync()) {
          Directory(out).deleteSync(recursive: true);
        }
        await extract();
        expect(FileSystemEntity.isLinkSync(p.join(out, 'a', 'b', 'd')), isTrue);
        expect(File(p.join(out, 'a', 'x.txt')).existsSync(), isFalse);
      }
    });

    test('are not written through by later entries', () async {
      final archive = Archive()
        ..add(ArchiveFile.directory('d'))
        ..add(ArchiveFile.symlink('l', 'd'))
        ..add(text('l/x.txt', 'x'));
      final zip = p.join(dir.path, 'in.zip');
      File(zip).writeAsBytesSync(ZipEncoder().encodeBytes(archive));
      final tar = p.join(dir.path, 'in.tar');
      File(tar).writeAsBytesSync(TarEncoder().encodeBytes(archive));
      for (final extract in <Future<void> Function()>[
        () async => extractArchiveToDiskSync(archive, out),
        () => extractArchiveToDisk(archive, out),
        () => extractFileToDisk(zip, out),
        () => extractFileToDisk(tar, out),
      ]) {
        if (Directory(out).existsSync()) {
          Directory(out).deleteSync(recursive: true);
        }
        await extract();
        expect(FileSystemEntity.isLinkSync(p.join(out, 'l')), isTrue);
        expect(File(p.join(out, 'd', 'x.txt')).existsSync(), isFalse);
      }
    });

    test('replace empty directory on disk', () async {
      final archive = Archive()
        ..add(text('lib64/a.txt', 'a'))
        ..add(ArchiveFile.symlink('lib', 'lib64'));
      final zip = p.join(dir.path, 'in.zip');
      File(zip).writeAsBytesSync(ZipEncoder().encodeBytes(archive));
      final tar = p.join(dir.path, 'in.tar');
      File(tar).writeAsBytesSync(TarEncoder().encodeBytes(archive));
      for (final extract in <Future<void> Function()>[
        () async => extractArchiveToDiskSync(archive, out),
        () => extractArchiveToDisk(archive, out),
        () => extractFileToDisk(zip, out),
        () => extractFileToDisk(tar, out),
      ]) {
        if (Directory(out).existsSync()) {
          Directory(out).deleteSync(recursive: true);
        }
        Directory(p.join(out, 'lib')).createSync(recursive: true);
        await extract();
        expect(FileSystemEntity.isLinkSync(p.join(out, 'lib')), isTrue);
        expect(File(p.join(out, 'lib', 'a.txt')).readAsStringSync(), 'a');
      }
    });

    // GHSA-rmvx-pwjw-2c8j: d is an empty directory when the link in it is
    // recorded, and then becomes a link itself.
    group('in a directory replaced by a link', () {
      late Directory neighbour;
      setUp(() =>
          neighbour = Directory(p.join(dir.path, 'neighbour'))..createSync());

      Future<void> extract(List<ArchiveFile> entries) async {
        final archive = Archive();
        entries.forEach(archive.add);
        final tar = p.join(dir.path, 'test.tar');
        File(tar).writeAsBytesSync(TarEncoder().encodeBytes(archive));
        await extractFileToDisk(tar, out, verify: true, throwOnError: true);
        final synced = p.join(dir.path, 'sync', 'out');
        Directory(p.join(dir.path, 'sync', 'neighbour'))
            .createSync(recursive: true);
        extractArchiveToDiskSync(archive, synced);
        expect(neighbour.listSync(followLinks: false), isEmpty);
        expect(
            Directory(p.join(dir.path, 'sync', 'neighbour'))
                .listSync(followLinks: false),
            isEmpty);
      }

      test('are not made outside the output', () async {
        await extract([
          ArchiveFile.directory('z'),
          text('payload.txt', 'dummy'),
          ArchiveFile.symlink('d/planted.txt', '../out/payload.txt'),
          ArchiveFile.symlink('d', 'm/n/o/../../neighbour'),
          ArchiveFile.symlink('m/n/o', '../../z'),
        ]);
      });

      // Windows drops `..` from a target before following the links in it, so
      // it takes a link that leads outside once x moves it. With D and d the
      // names differ, but are the same on Windows and macOS.
      for (final name in ['d', 'D']) {
        test('are not made outside through a moved link, $name', () async {
          await extract([
            ArchiveFile.directory('s/t'),
            text('payload.txt', 'dummy'),
            ArchiveFile.symlink('$name/planted.txt', '../out/payload.txt'),
            ArchiveFile.symlink('d', 'r/p/w/x/q/neighbour'),
            ArchiveFile.symlink('r/p/w/x/q', '../../..'),
            ArchiveFile.symlink('r/p/w/x', '../../../s/t'),
          ]);
        });
      }

      test('are not made elsewhere inside, pointing outside', () async {
        // From k/l/d the target is k/neighbour, from s it is beside out.
        await extract([
          ArchiveFile.directory('s/t'),
          ArchiveFile.symlink('k/l/d/leak', '../../neighbour'),
          ArchiveFile.symlink('k/l/d', '../../r/p/x/q/s'),
          ArchiveFile.symlink('r/p/x/q', '../..'),
          ArchiveFile.symlink('r/p/x', '../../s/t'),
        ]);
        expect(FileSystemEntity.isLinkSync(p.join(out, 's', 'leak')), isFalse);
      });
    });

    // The system ends a path at a NUL: this link would point at `..`
    test('with a NUL in the target are not made', () async {
      final archive = Archive()
        ..add(text('a', 'a'))
        ..add(ArchiveFile.symlink('l', '..\u0000x'))
        ..add(ArchiveFile.symlink('m', 'a'));
      final zip = p.join(dir.path, 'a.zip');
      File(zip).writeAsBytesSync(ZipEncoder().encodeBytes(archive));
      await extractFileToDisk(zip, out, verify: true);
      expect(FileSystemEntity.typeSync(p.join(out, 'l'), followLinks: false),
          FileSystemEntityType.notFound);
      expect(FileSystemEntity.isLinkSync(p.join(out, 'm')), isTrue);
    });

    test('to a drive relative path are not made', () {
      for (final target in ['C:a', 'c:../a', 'C:']) {
        extractArchiveToDiskSync(
            Archive()..add(ArchiveFile.symlink('l', target)), out);
        expect(FileSystemEntity.typeSync(p.join(out, 'l'), followLinks: false),
            FileSystemEntityType.notFound,
            reason: target);
      }
    }, testOn: 'windows');

    test('to other links are still made', () {
      final archive = Archive()
        ..add(text('a.txt', 'a'))
        ..add(ArchiveFile.symlink('c', 'b'))
        ..add(ArchiveFile.symlink('b', 'a.txt'));
      extractArchiveToDiskSync(archive, out);
      expect(File(p.join(out, 'c')).readAsStringSync(), 'a');
    });

    test('from a tar hard link point at the right file', () async {
      final tar = Uint8List.fromList([
        ...tarHeader('dir/a', 1, TarFile.normalFile),
        ...tarBlock([0x61]),
        ...tarHeader('dir/b', 0, TarFile.hardLink)
          ..setRange(157, 162, ascii.encode('dir/a')),
        ...Uint8List(1024),
      ]);
      // The header checksum is not checked without verify.
      final archive = TarDecoder().decodeBytes(tar);
      expect(archive.findFile('dir/b')!.symbolicLink, 'a');
      extractArchiveToDiskSync(archive, out);
      expect(File(p.join(out, 'dir', 'b')).readAsStringSync(), 'a');
    });
  });

  test('a name with a NUL is not written cut short', () {
    final archive = Archive()
      ..add(text('a.exe\u0000.jpg', 'a'))
      ..add(text('b', 'b'));
    extractArchiveToDiskSync(archive, out);
    expect(Directory(out).listSync().map((f) => p.basename(f.path)), ['b']);
  });

  group('output path spelled differently from the disk', () {
    // The output directory resolves to another spelling than the one given,
    // so entries are checked against its real path, not its text.
    Archive withEscape() => Archive()
      ..add(text('a/b.txt', 'kept'))
      ..add(ArchiveFile.symlink('l', '..'))
      ..add(text('l/x', 'escaped'));

    void expectExtracted(String outPath) {
      expect(File(p.join(outPath, 'a', 'b.txt')).readAsStringSync(), 'kept');
      expect(File(p.join(dir.path, 'x')).existsSync(), isFalse);
    }

    test('in letter case', () {
      Directory(p.join(dir.path, 'Out')).createSync();
      final lower = p.join(dir.path, 'out');
      if (!Directory(lower).existsSync()) {
        markTestSkipped('the file system is case-sensitive');
        return;
      }
      extractArchiveToDiskSync(withEscape(), lower);
      expectExtracted(lower);
    });

    test('as a Windows 8.3 short name', () {
      final long = Directory(p.join(dir.path, 'long_directory_name'))
        ..createSync();
      // A quoted path in the command would reach cmd as \" and be echoed
      // back unchanged, so the directory is given as the working directory
      final result = Process.runSync(
          'cmd', ['/c', 'for %I in (.) do @echo %~sI'],
          workingDirectory: long.path);
      final short = (result.stdout as String).trim();
      if (result.exitCode != 0 || short.isEmpty || short == long.path) {
        markTestSkipped('the volume has no 8.3 names');
        return;
      }
      extractArchiveToDiskSync(withEscape(), short);
      expectExtracted(short);
    }, skip: Platform.isWindows ? null : 'Windows only');

    test('through a link', () {
      Directory(p.join(dir.path, 'real')).createSync();
      final link = p.join(dir.path, 'link');
      Link(link).createSync(p.join(dir.path, 'real'));
      extractArchiveToDiskSync(withEscape(), link);
      expectExtracted(link);
    });
  });

  test('extractTarFiles keeps entries inside the output', () {
    final archive = Archive()
      ..add(text('../outside.txt', 'escaped'))
      ..add(text('inside.txt', 'kept'));
    final path = p.join(dir.path, 'in.tar.gz');
    File(path).writeAsBytesSync(
        GZipEncoder().encodeBytes(TarEncoder().encodeBytes(archive)));

    extractTarFiles(path, out);
    expect(File(p.join(dir.path, 'outside.txt')).existsSync(), isFalse);
    expect(File(p.join(out, 'inside.txt')).readAsStringSync(), 'kept');
  });

  test('a tar cut inside a whole gzip leaves no short file', () async {
    final tar = TarEncoder().encodeBytes(
        Archive()..add(ArchiveFile.bytes('a.bin', Uint8List(100000))));
    final path = p.join(dir.path, 'cut.tar.gz');
    File(path).writeAsBytesSync(
        GZipEncoder().encodeBytes(tar.sublist(0, 512 + 50000)));

    await extractFileToDisk(path, p.join(dir.path, 'quiet'));
    expect(File(p.join(dir.path, 'quiet', 'a.bin')).existsSync(), isFalse);

    await expectLater(
        extractFileToDisk(path, p.join(dir.path, 'strict'), throwOnError: true),
        throwsA(isA<ArchiveException>()));
    expect(File(p.join(dir.path, 'strict', 'a.bin')).existsSync(), isFalse);

    expect(() => extractTarFiles(path, p.join(dir.path, 'command')),
        throwsA(isA<ArchiveException>()));
    expect(File(p.join(dir.path, 'command', 'a.bin')).existsSync(), isFalse);
  });

  test('a tar header with a size that is not a number leaves no file',
      () async {
    final header = tarHeader('bad', 3, TarFile.normalFile)
      ..setRange(124, 136, ascii.encode('zzzzzzzzzzz\x00'))
      ..setRange(148, 156, ascii.encode('        '));
    final sum = header.fold<int>(0, (a, b) => a + b);
    header.setRange(
        148, 156, ascii.encode('${sum.toRadixString(8).padLeft(6, '0')}\x00 '));
    final path = p.join(dir.path, 'bad.tar');
    File(path).writeAsBytesSync([
      ...header,
      ...tarBlock(ascii.encode('abc')),
      ...tarHeader('ok.txt', 2, TarFile.normalFile),
      ...tarBlock(ascii.encode('ok')),
      ...Uint8List(1024),
    ]);

    for (final strict in [false, true]) {
      final output = p.join(dir.path, 'out-$strict');
      await expectLater(extractFileToDisk(path, output, throwOnError: strict),
          throwsA(isA<ArgumentError>()));
      expect(Directory(output).listSync(), isEmpty);
    }
  });

  test('an entry that fails to decode leaves no file', () async {
    final archive = Archive()..add(text('a.txt', 'a' * 10000));
    final zip = ZipEncoder().encodeBytes(archive);
    // Claim 100 bytes, which the entry decodes past.
    final view = ByteData.sublistView(zip);
    for (var i = 0; i + 4 <= zip.length; i++) {
      final signature = view.getUint32(i, Endian.little);
      if (signature == 0x04034b50) {
        view.setUint32(i + 22, 100, Endian.little);
      } else if (signature == 0x02014b50) {
        view.setUint32(i + 24, 100, Endian.little);
      }
    }
    final path = p.join(dir.path, 'in.zip');
    File(path).writeAsBytesSync(zip);

    await expectLater(
        extractFileToDisk(path, out), throwsA(isA<ArchiveLimitException>()));
    expect(File(p.join(out, 'a.txt')).existsSync(), isFalse);

    final strict = p.join(dir.path, 'strict');
    await expectLater(extractFileToDisk(path, strict, throwOnError: true),
        throwsA(isA<ArchiveException>()));
    expect(File(p.join(strict, 'a.txt')).existsSync(), isFalse);
  });

  test('tampered AES entry stops extraction and leaves no file', () async {
    final zip = ZipEncoder(password: 'pw').encodeBytes(Archive()
      ..add(text('a.txt', 'a' * 50000)..compression = CompressionType.none));
    zip[100] ^= 1;
    final path = p.join(dir.path, 'in.zip');
    File(path).writeAsBytesSync(zip);

    await expectLater(extractFileToDisk(path, out, password: 'pw'),
        throwsA(isA<ArchiveMacException>()));
    expect(File(p.join(out, 'a.txt')).existsSync(), isFalse);

    final archive = ZipDecoder().decodeBytes(zip, password: 'pw');
    await expectLater(extractArchiveToDisk(archive, p.join(dir.path, 'async')),
        throwsA(isA<ArchiveMacException>()));
    expect(File(p.join(dir.path, 'async', 'a.txt')).existsSync(), isFalse);
    expect(() => extractArchiveToDiskSync(archive, p.join(dir.path, 'sync')),
        throwsA(isA<ArchiveMacException>()));
    expect(File(p.join(dir.path, 'sync', 'a.txt')).existsSync(), isFalse);
  });
}
