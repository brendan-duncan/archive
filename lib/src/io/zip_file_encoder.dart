import 'dart:io';

import 'package:path/path.dart' as path;

import '../archive/archive_file.dart';
import '../archive/compression_type.dart';
import '../codecs/zip_encoder.dart';
import '../util/_file_handle_io.dart';
import '../util/input_file_stream.dart';
import '../util/output_file_stream.dart';
import '_disk_mode.dart';
import '_part_file_writer.dart';
import 'zip_file_progress.dart';

class ZipFileEncoder {
  late OutputFileStream _output;
  late ZipEncoder _encoder;
  PartFileWriter? _parts;
  int? _level;
  final String? password;

  static const store = 0;
  static const gzip = 1;

  ZipFileEncoder({this.password});

  /// Zips a [dir] to a Zip file asynchronously.
  ///
  /// {@macro ZipFileEncoder.partSize}
  Future<void> zipDirectory(Directory dir,
      {String? filename,
      int? level,
      bool followLinks = true,
      void Function(double)? onProgress,
      DateTime? modified,
      ZipFileProgress? filter,
      int? partSize}) async {
    final outputPath = _composeZipDirectoryPath(dir: dir, filename: filename);
    create(outputPath,
        level: level ??= gzip, modified: modified, partSize: partSize);

    // A callback that throws keeps a valid zip of the entries added before it,
    // as cancel does. Any other failure deletes the incomplete zip, as
    // TarFileEncoder does
    var callbackFailed = false;
    T call<T>(T Function() callback) {
      try {
        return callback();
      } catch (_) {
        callbackFailed = true;
        rethrow;
      }
    }

    try {
      await addDirectory(dir,
          includeDirName: false,
          level: level,
          followLinks: followLinks,
          onProgress: onProgress == null
              ? null
              : (value) => call(() => onProgress(value)),
          filter: filter == null
              ? null
              : (entry, value) => call(() => filter(entry, value)));
    } catch (_) {
      if (callbackFailed) {
        try {
          await close();
        } catch (_) {}
      } else {
        try {
          await _output.close();
        } catch (_) {}
        try {
          final parts = _parts;
          if (parts != null) {
            parts.deleteSync();
          } else {
            await File(outputPath).delete();
          }
        } catch (_) {}
      }
      rethrow;
    }
    await close();
  }

  /// Composes the path (target) of the Zip file after a [Directory] is zipped.
  ///
  /// {@template ZipFileEncoder._composeZipDirectoryPath.filename}
  /// [filename] determines where the Zip file will be created. If [filename]
  /// is not specified, the name of the directory will be used with a '.zip'
  /// extension. If [filename] is within [dir], it will throw a [FormatException].
  /// {@endtemplate}
  ///
  /// See also:
  ///
  /// * [zipDirectory] for the methods that use this logic.
  String _composeZipDirectoryPath({
    required Directory dir,
    required String? filename,
  }) {
    final dirPath = dir.path;

    if (filename == null) {
      return '$dirPath.zip';
    }

    if (path.isWithin(dirPath, filename)) {
      throw FormatException(
        'filename must not be within the directory being zipped',
        filename,
      );
    }

    return filename;
  }

  void open(String zipPath) => create(zipPath);

  /// Creates the zip at [zipPath].
  ///
  /// {@template ZipFileEncoder.partSize}
  /// With [partSize] the zip is split into files of at most that many bytes,
  /// named as the zip with `.001`, `.002` and so on after it, as 7-Zip does. Put
  /// together they are the zip. Later parts left from an earlier zip at the same
  /// path are deleted.
  /// {@endtemplate}
  void create(String zipPath, {int? level, DateTime? modified, int? partSize}) {
    if (partSize == null) {
      createWithStream(OutputFileStream(zipPath),
          level: level, modified: modified);
      return;
    }
    final parts = PartFileWriter(zipPath, partSize);
    createWithStream(OutputFileStream.withFileHandle(parts),
        level: level, modified: modified);
    _parts = parts;
  }

  void createWithStream(
    OutputFileStream outputFileStream, {
    int? level,
    DateTime? modified,
  }) {
    _output = outputFileStream;
    _parts = null;
    _level = level;
    // Without streamed ZipEncoder compressed each deflated entry into memory:
    // 1042 MB for 920 MB file at level 1, 667 MB at level 6. With streamed it
    // writes sizes in data descriptor after data and needs 19 MB
    _encoder = ZipEncoder(password: password, streamed: true);
    _encoder.startEncode(_output, level: level, modified: modified);
  }

  /// Adds the files under [dir] to the zip. An empty directory is stored
  /// when [includeDirName] is true, and [filter] is then called with [dir]
  /// itself.
  void addDirectorySync(Directory dir,
      {bool includeDirName = true,
      int? level,
      bool followLinks = true,
      void Function(double)? onProgress,
      ZipFileProgress? filter}) {
    final dirName = path.basename(dir.path);
    final files = dir.listSync(recursive: true, followLinks: followLinks);
    if (files.isEmpty && includeDirName) {
      _addEmptyRoot(dir, filter);
    }
    final amount = files.length;
    var current = 0;
    for (final file in files) {
      final progress = ++current / amount;
      if (filter != null) {
        final operation = filter(file, progress);
        if (operation == ZipFileOperation.cancel) {
          break;
        }
        if (operation == ZipFileOperation.skip) {
          continue;
        }
      }
      if (file is Directory) {
        var filename = path.relative(file.path, from: dir.path);
        filename = path.posix.fromUri(path.toUri(filename));
        filename = includeDirName ? '$dirName/$filename' : filename;

        _addDirectoryEntry(file, filename);
      } else if (file is File) {
        final dirName = path.basename(dir.path);
        var relPath = path.relative(file.path, from: dir.path);
        relPath = path.posix.fromUri(path.toUri(relPath));
        addFileSync(
          file,
          includeDirName ? '$dirName/$relPath' : relPath,
          level,
        );
        onProgress?.call(progress);
      }
    }
  }

  /// Asynchronous version of [addDirectorySync].
  Future<void> addDirectory(Directory dir,
      {bool includeDirName = true,
      int? level,
      bool followLinks = true,
      void Function(double)? onProgress,
      ZipFileProgress? filter}) async {
    final dirName = path.basename(dir.path);
    // Without callbacks entries are added as the directory is listed. Progress
    // needs the count, so the tree is listed once and then added
    final listing = dir.list(recursive: true, followLinks: followLinks);
    var amount = 0;
    var files = listing;
    if (filter != null || onProgress != null) {
      final all = await listing.toList();
      amount = all.length;
      files = Stream.fromIterable(all);
    }
    var current = 0;
    await for (final file in files) {
      current++;
      final progress = amount == 0 ? 0.0 : current / amount;
      if (filter != null) {
        final operation = filter(file, progress);
        if (operation == ZipFileOperation.cancel) {
          break;
        }
        if (operation == ZipFileOperation.skip) {
          continue;
        }
      }
      if (file is Directory) {
        var filename = path.relative(file.path, from: dir.path);
        filename = path.posix.fromUri(path.toUri(filename));
        filename = includeDirName ? '$dirName/$filename' : filename;
        _addDirectoryEntry(file, filename);
      } else if (file is File) {
        final dirName = path.basename(dir.path);
        var relPath = path.relative(file.path, from: dir.path);
        relPath = path.posix.fromUri(path.toUri(relPath));
        await addFile(
          file,
          includeDirName ? '$dirName/$relPath' : relPath,
          level,
        );
        onProgress?.call(progress);
      }
    }
    if (current == 0 && includeDirName) {
      _addEmptyRoot(dir, filter);
    }
  }

  void _addEmptyRoot(Directory dir, ZipFileProgress? filter) {
    final name = path.basename(path.normalize(dir.absolute.path));
    if (path.isAbsolute(name) ||
        (filter != null && filter(dir, 1.0) != ZipFileOperation.include)) {
      return;
    }
    _addDirectoryEntry(dir, name);
  }

  void _addDirectoryEntry(Directory dir, String name) {
    final entry = ArchiveFile.directory(name);
    final stat = dir.statSync();
    entry.mode = diskMode(stat);
    entry.lastModTime = stat.modified.millisecondsSinceEpoch ~/ 1000;
    _encoder.add(entry);
  }

  void addFileSync(File file, [String? filename, int? level]) {
    final fileStream =
        InputFileStream.withFileHandle(FileHandle.fromFile(file));
    try {
      filename ??= path.basename(file.path);
      filename = path.posix.fromUri(path.toUri(filename));
      final archiveFile = ArchiveFile.stream(filename, fileStream);

      archiveFile.lastModTime =
          (file.lastModifiedSync()).millisecondsSinceEpoch ~/ 1000;
      archiveFile.mode = diskMode(file.statSync());

      _add(archiveFile, level);
    } finally {
      // ZipEncoder normally closes entries itself, but validation failures
      // before its close callback must not leak the input file handle.
      fileStream.closeSync();
    }
  }

  Future<void> addFile(File file, [String? filename, int? level]) async {
    final fileStream =
        InputFileStream.withFileHandle(FileHandle.fromFile(file));
    try {
      filename ??= path.basename(file.path);
      filename = path.posix.fromUri(path.toUri(filename));
      final archiveFile = ArchiveFile.stream(filename, fileStream);

      archiveFile.lastModTime =
          (await file.lastModified()).millisecondsSinceEpoch ~/ 1000;
      archiveFile.mode = diskMode(await file.stat());

      _add(archiveFile, level);
    } finally {
      await fileStream.close();
    }
  }

  void addArchiveFile(ArchiveFile file) {
    _add(file, null);
  }

  void _add(ArchiveFile file, int? level) {
    // ZipEncoder took store as deflate level 0: it buffered whole entry in
    // memory, 2 GB for 1 GB file, and wrote method 8. We set method 0, which
    // ZipEncoder writes straight from file
    if ((level ?? _level) != store || file.compression != null) {
      _encoder.add(file, level: level);
      return;
    }
    final previous = file.compression;
    file.compression = CompressionType.none;
    try {
      _encoder.add(file, level: level);
    } finally {
      file.compression = previous;
    }
  }

  void closeSync() {
    try {
      _encoder.endEncode();
    } finally {
      _output.closeSync();
    }
  }

  Future<void> close() async {
    try {
      _encoder.endEncode();
    } finally {
      await _output.close();
    }
  }
}
