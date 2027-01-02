import 'dart:io';
import 'package:path/path.dart' as path;

import '../archive/archive.dart';
import '../archive/archive_file.dart';
import '../util/_file_handle_io.dart';
import '../util/input_file_stream.dart';
import '_disk_mode.dart';

Archive createArchiveFromDirectory(Directory dir,
    {bool includeDirName = true}) {
  final archive = Archive();

  final dirName = path.basename(dir.path);
  final files = dir.listSync(recursive: true);
  for (final file in files) {
    // If it's a Directory, only add empty directories
    if (file is Directory) {
      var filename = path.relative(file.path, from: dir.path);
      filename = path.posix.joinAll(path.split(filename));
      filename = includeDirName ? ('$dirName/$filename') : filename;
      final af = ArchiveFile.directory('$filename/');
      af.mode = diskMode(file.statSync());
      archive.add(af);
    } else if (file is File) {
      // It's a File
      var filename = path.relative(file.path, from: dir.path);
      filename = path.posix.joinAll(path.split(filename));
      filename = includeDirName ? ('$dirName/$filename') : filename;

      final fileStream =
          InputFileStream.withFileHandle(FileHandle.fromFile(file));
      final af = ArchiveFile.stream(filename, fileStream);
      af.lastModTime = file.lastModifiedSync().millisecondsSinceEpoch ~/ 1000;
      af.mode = diskMode(file.statSync());

      archive.add(af);
    }
  }

  return archive;
}
