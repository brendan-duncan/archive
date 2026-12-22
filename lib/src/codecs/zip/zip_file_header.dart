import 'dart:convert';
import 'dart:typed_data';

import '../../util/_zip_name.dart';
import '../../util/archive_exception.dart';
import '../../util/input_memory_stream.dart';
import '../../util/input_stream.dart';
import 'zip_file.dart';

/// Provides information about a file, used by [ZipDecoder].
class ZipFileHeader {
  static const signature = 0x02014b50;
  int versionMadeBy = 0;
  int versionNeededToExtract = 0;
  int generalPurposeBitFlag = 0;
  int compressionMethod = 0;
  int lastModifiedFileTime = 0;
  int lastModifiedFileDate = 0;
  int crc32 = 0;
  int compressedSize = 0;
  int uncompressedSize = 0;
  int diskNumberStart = 0;
  int internalFileAttributes = 0;
  int externalFileAttributes = 0;
  int localHeaderOffset = 0;
  String filename = '';
  Uint8List? extraField;
  String fileComment = '';
  ZipFile? _file;
  void Function()? _readFile;

  /// The entry's local header and data, read from the archive when first asked
  /// for, so listing the central directory does not seek to every entry.
  ///
  /// The archive's stream has to be open still when this is first read. A
  /// damaged local header throws here, and again on every later read, rather
  /// than during [ZipDirectory.read].
  ZipFile? get file {
    final read = _readFile;
    if (read != null) {
      read();
      // Only once it succeeded, so a failure is not followed by a null
      _readFile = null;
    }
    return _file;
  }

  set file(ZipFile? value) {
    _readFile = null;
    _file = value;
  }

  void read(InputStream input,
      {InputStream? fileBytes,
      String? password,
      bool verify = false,
      int prefix = 0,
      int Function(int disk)? diskStart,
      Encoding? filenameEncoding}) {
    versionMadeBy = input.readUint16();
    versionNeededToExtract = input.readUint16();
    generalPurposeBitFlag = input.readUint16();
    compressionMethod = input.readUint16();
    lastModifiedFileTime = input.readUint16();
    lastModifiedFileDate = input.readUint16();
    crc32 = input.readUint32();
    compressedSize = input.readUint32();
    uncompressedSize = input.readUint32();
    final fnameLen = input.readUint16();
    final extraLen = input.readUint16();
    final commentLen = input.readUint16();
    diskNumberStart = input.readUint16();
    internalFileAttributes = input.readUint16();
    externalFileAttributes = input.readUint32();
    localHeaderOffset = input.readUint32();

    if (verify && fnameLen + extraLen + commentLen > input.length) {
      throw ArchiveException('zip: central directory header is damaged');
    }

    final nameBytes = input.readBytes(fnameLen).toUint8List();
    filename = zipName(nameBytes, generalPurposeBitFlag, filenameEncoding);
    String? unicodePath;

    if (extraLen > 0) {
      final extraBytes = input.readBytes(extraLen);
      extraField = extraBytes.toUint8List();

      // In some zip or apk files, if the extra field is less than 4 bytes,
      // we ignore it for better compatibility.
      if (extraLen >= 4) {
        final extra = InputMemoryStream(extraField!);
        while (extra.length >= 4) {
          final id = extra.readUint16();
          var size = extra.readUint16();
          final extraBytes = extra.readBytes(size);

          if (id == 1) {
            // Zip64 extended information
            // The following is the layout of the zip64 extended
            // information "extra" block. If one of the size or
            // offset fields in the Local or Central directory
            // record is too small to hold the required data,
            // a Zip64 extended information record is created.
            // The order of the fields in the zip64 extended
            // information record is fixed, but the fields MUST
            // only appear if the corresponding Local or Central
            // directory record field is set to 0xFFFF or 0xFFFFFFFF.
            // Original
            // Size       8 bytes    Original uncompressed file size
            // Compressed
            // Size       8 bytes    Size of compressed data
            // Relative Header
            // Offset     8 bytes    Offset of local header record
            // Disk Start
            // Number     4 bytes    Number of the disk on which
            // this file starts
            if (size >= 8 && uncompressedSize == 0xffffffff) {
              uncompressedSize = extraBytes.readUint64();
              size -= 8;
            }
            if (size >= 8 && compressedSize == 0xffffffff) {
              compressedSize = extraBytes.readUint64();
              size -= 8;
            }
            if (size >= 8 && localHeaderOffset == 0xffffffff) {
              localHeaderOffset = extraBytes.readUint64();
              size -= 8;
            }
            if (size >= 4 && diskNumberStart == 0xffff) {
              diskNumberStart = extraBytes.readUint32();
              size -= 4;
            }
          } else if (id == 0x7075) {
            unicodePath = zipUnicodePath(nameBytes, extraBytes);
          }
        }
      }
    }

    if (diskStart != null) {
      localHeaderOffset += diskStart(diskNumberStart);
    }

    if (commentLen > 0) {
      fileComment = input.readString(size: commentLen);
    }

    // The offset may count the prefix already. A local header with this
    // entry's name is preferred, so an offset that counts it twice and lands
    // on another entry's local header is not taken for this one.
    if (prefix != 0 &&
        fileBytes != null &&
        _localHeaderAt(fileBytes, localHeaderOffset, nameBytes) >
            _localHeaderAt(fileBytes, localHeaderOffset + prefix, nameBytes)) {
      if (verify) {
        throw ArchiveException('zip: central directory is damaged');
      }
      prefix = 0;
    }
    localHeaderOffset += prefix;

    if (fileBytes != null) {
      _readFile = () {
        // Read after the directory, so leave the stream where it was.
        final position = fileBytes.position;
        fileBytes.setPosition(localHeaderOffset);
        try {
          _file = ZipFile(this)
            ..read(fileBytes,
                password: password,
                verify: verify,
                filenameEncoding: filenameEncoding);
        } finally {
          fileBytes.setPosition(position);
        }
        if (unicodePath != null) {
          _file!.filename = unicodePath;
        }
      };
    }
    if (unicodePath != null) {
      filename = unicodePath;
    }
  }

  /// 0 if there is no local header at [position], 1 if there is one with a
  /// name other than [name], and 2 if there is one with [name].
  int _localHeaderAt(InputStream input, int position, Uint8List name) {
    if (position < 0) {
      return 0;
    }
    input.setPosition(position);
    if (input.length < 30 || input.readUint32() != ZipFile.zipSignature) {
      return 0;
    }
    input.skip(22);
    final nameLen = input.readUint16();
    if (nameLen != name.length || input.length < 2 + nameLen) {
      return 1;
    }
    input.skip(2);
    final localName = input.readBytes(nameLen).toUint8List();
    for (var i = 0; i < nameLen; i++) {
      if (localName[i] != name[i]) {
        return 1;
      }
    }
    return 2;
  }

  @override
  String toString() => filename;
}
