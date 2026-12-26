import 'dart:io';

import '../codecs/zip/zip_directory.dart';
import '../util/input_file_stream.dart';

final _numbered = RegExp(
    r'^(.+\.(?:zip|tar|tgz|tbz|txz|tzst|tar\.(?:gz|bz2|xz|zst)))\.\d{3,}$',
    caseSensitive: false);
final _splitZip = RegExp(r'^(.+\.)z\d{2,}$', caseSensitive: false);

/// The files that the archive at [path] is split into, in order. It is just
/// [path] if the archive is not split.
///
/// [path] can be any of the parts. Two ways to split are known:
///
/// * `a.zip.001`, `a.zip.002` and so on, as 7-Zip and
///   `ZipFileEncoder.create(partSize:)` write. The parts of a tar, compressed
///   or not, are found too.
/// * `a.z01`, `a.z02` and so on, with `a.zip` as the last part, as WinZip, WinRAR
///   and `zip -s` write. The zip says how many there are, so the first one that
///   is missing after `.z01` is listed all the same, and those after it are not.
///
/// Read them with `InputFileStream.fromParts`.
List<String> archivePartPaths(String path) {
  final stem = _numbered.firstMatch(path)?[1];
  if (stem != null) {
    final parts = <String>[];
    while (true) {
      final part = numberedPartPath(stem, parts.length + 1);
      if (!File(part).existsSync()) {
        return parts.isEmpty ? [path] : parts;
      }
      parts.add(part);
    }
  }

  var last = path;
  final base = _splitZip.firstMatch(path)?[1];
  if (base != null) {
    final names = ['${base}zip', '${base}ZIP'];
    last =
        names.firstWhere((name) => File(name).existsSync(), orElse: () => path);
  }
  if (!last.toLowerCase().endsWith('.zip')) {
    return [path];
  }
  final prefix = last.substring(0, last.length - 3);
  String part(String z, int number) => '$prefix$z${'$number'.padLeft(2, '0')}';
  for (final z in ['z', 'Z']) {
    if (File(part(z, 1)).existsSync()) {
      // The count is a claim, up to 2^32 in a zip of a few hundred bytes, so
      // the list ends at the first part that is not there
      final count = _lastDisk(last);
      final parts = <String>[];
      for (var i = 1; i <= count; i++) {
        parts.add(part(z, i));
        if (!File(parts.last).existsSync()) {
          break;
        }
      }
      return parts..add(last);
    }
  }
  return [path];
}

/// The path of the archive that [path] is a numbered part of, or [path].
String withoutPartNumber(String path) => _numbered.firstMatch(path)?[1] ?? path;

/// The path of part [number], counted from 1, of an archive at [path] that is
/// split into numbered files.
String numberedPartPath(String path, int number) =>
    '$path.${'$number'.padLeft(3, '0')}';

/// The number of the last part of the zip whose last part is at [path], which
/// is 0 for a zip that is not split.
int _lastDisk(String path) {
  final input = InputFileStream(path);
  final directory = ZipDirectory();
  try {
    // The rest of the directory can be in another part, and only the end record
    // is needed
    directory.headers(input, files: false).iterator.moveNext();
  } on FormatException {
    // As above
  } finally {
    input.closeSync();
  }
  return directory.numberOfThisDisk;
}
