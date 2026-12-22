import 'dart:convert';
import 'dart:math';
import '../../util/archive_exception.dart';
import '../../util/input_file_stream.dart';
import '../../util/input_stream.dart';
import '../../util/multi_part_file_handle.dart';
import 'zip_file_header.dart';

/// The internal directory structure for a zip archive, used by [ZipDecoder].
class ZipDirectory {
  // End of Central Directory Record
  static const eocdSignature = 0x06054b50;
  static const zip64EocdLocatorSignature = 0x07064b50;
  static const zip64EocdLocatorSize = 20;
  static const zip64EocdSignature = 0x06064b50;
  static const zip64EocdSize = 56;
  // The smallest an EOCD record can be, which is the fixed fields with an
  // empty archive comment.
  static const eocdSize = 22;

  int filePosition = -1;
  int numberOfThisDisk = 0;
  int diskWithTheStartOfTheCentralDirectory = 0;
  int totalCentralDirectoryEntriesOnThisDisk = 0;
  int totalCentralDirectoryEntries = 0;
  int centralDirectorySize = 0;
  int centralDirectoryOffset = 0;
  String zipFileComment = '';
  final fileHeaders = <ZipFileHeader>[];

  void read(InputStream input,
      {String? password, bool verify = false, Encoding? filenameEncoding}) {
    fileHeaders.addAll(headers(input,
        password: password,
        verify: verify,
        filenameEncoding: filenameEncoding));
  }

  /// The central directory's entries, read one at a time as they are iterated,
  /// so a caller that walks a large archive and does not keep the headers
  /// holds one at a time. [fileHeaders] is left empty.
  ///
  /// Each iteration reads the directory again from [input], and sets this
  /// directory's fields such as [zipFileComment] again.
  ///
  /// A header's [ZipFileHeader.file] reads its entry from [input] when first
  /// asked for, so each header keeps a reference to [input]. With [files]
  /// false a header has no [ZipFileHeader.file] and keeps no reference to
  /// [input], for a caller that reads entries itself.
  Iterable<ZipFileHeader> headers(InputStream input,
      {String? password,
      bool verify = false,
      bool files = true,
      Encoding? filenameEncoding}) sync* {
    // The caller may read on from where the stream was, or decode it again,
    // so leave the read position as it was found.
    final pos = input.position;
    try {
      for (final header
          in _headers(input, password, verify, files, filenameEncoding)) {
        input.setPosition(pos);
        yield header;
      }
    } finally {
      input.setPosition(pos);
    }
  }

  Iterable<ZipFileHeader> _headers(InputStream input, String? password,
      bool verify, bool files, Encoding? filenameEncoding) sync* {
    filePosition = _findSignature(input);
    if (filePosition < 0) {
      return;
    }

    input.setPosition(filePosition);
    final sig = input.readUint32();
    if (sig != eocdSignature) {
      return;
    }
    numberOfThisDisk = input.readUint16();
    diskWithTheStartOfTheCentralDirectory = input.readUint16();
    totalCentralDirectoryEntriesOnThisDisk = input.readUint16();
    totalCentralDirectoryEntries = input.readUint16();
    centralDirectorySize = input.readUint32();
    centralDirectoryOffset = input.readUint32();

    final len = input.readUint16();
    if (verify && len > input.length) {
      throw ArchiveException('zip: archive comment is truncated');
    }
    if (len > 0) {
      zipFileComment = input.readString(size: len, utf8: false);
    }

    _readZip64Data(input);
    centralDirectoryOffset +=
        _diskStart(input, diskWithTheStartOfTheCentralDirectory);

    var prefix = 0;
    final start = _prefixStart(input);
    if (start > centralDirectoryOffset &&
        !_signatureAt(input, centralDirectoryOffset, ZipFileHeader.signature)) {
      prefix = start - centralDirectoryOffset;
      centralDirectoryOffset = start;
    }

    if (centralDirectoryOffset < 0 ||
        centralDirectorySize < 0 ||
        centralDirectoryOffset > filePosition ||
        (verify &&
            centralDirectorySize > filePosition - centralDirectoryOffset)) {
      if (verify) {
        throw ArchiveException('zip: central directory is damaged');
      }
      return;
    }

    final dirContent = input.subset(
        position: centralDirectoryOffset,
        length: centralDirectorySize,
        bufferSize: min(centralDirectorySize, 1024));
    // Passed even without [files], since a prefixed archive's local header
    // offsets are checked against it.
    final fileBytes = verify
        ? input.subset(position: 0, length: centralDirectoryOffset)
        : input;

    var count = 0;
    while (!dirContent.isEOS) {
      final fileSig = dirContent.length >= 46 ? dirContent.readUint32() : 0;
      if (fileSig != ZipFileHeader.signature) {
        if (verify && !_hasPrefix(input)) {
          throw ArchiveException('zip: central directory is damaged');
        }
        break;
      }
      final header = ZipFileHeader()
        ..read(dirContent,
            fileBytes: fileBytes,
            password: password,
            verify: verify,
            prefix: prefix,
            diskStart: (disk) => _diskStart(input, disk),
            filenameEncoding: filenameEncoding);
      if (!files) {
        // Drops the reader that would read the entry, and with it the stream.
        header.file = null;
      }
      count++;
      yield header;
    }
    if (verify && count % 0x10000 != totalCentralDirectoryEntries % 0x10000) {
      throw ArchiveException(
          'zip: central directory entry count does not match');
    }
  }

  /// Where [disk], a part of a split zip, starts in [input]. Offsets in a split
  /// zip count from the start of a part. In a zip cut into pieces after it was
  /// written they count from the start of the first, which is disk 0.
  static int _diskStart(InputStream input, int disk) {
    if (input is! InputFileStream || input.fileOffset != 0) {
      return 0;
    }
    final parts = input.fileBuffer.file;
    return parts is MultiPartFileHandle && disk >= 0 && disk < parts.partCount
        ? parts.partStart(disk)
        : 0;
  }

  // do not accidentally recognize sfx as bad file
  bool _hasPrefix(InputStream input) => _prefixStart(input) >= 0;

  int _prefixStart(InputStream input) {
    var end = filePosition;
    final locator = end - zip64EocdLocatorSize;
    if (locator >= 0) {
      input.setPosition(locator);
      if (input.readUint32() == zip64EocdLocatorSignature) {
        end = locator - zip64EocdSize;
      }
    }
    final start = end - centralDirectorySize;
    if (start < 0 || start == centralDirectoryOffset) {
      return -1;
    }
    return _signatureAt(input, start, ZipFileHeader.signature) ? start : -1;
  }

  bool _signatureAt(InputStream input, int position, int signature) {
    if (position < 0) {
      return false;
    }
    input.setPosition(position);
    return input.length >= 4 && input.readUint32() == signature;
  }

  void _readZip64Data(InputStream input) {
    final ip = input.position;
    // Check for zip64 data.

    // Zip64 end of central directory locator
    // signature                       4 bytes  (0x07064b50)
    // number of the disk with the
    // start of the zip64 end of
    // central directory               4 bytes
    // relative offset of the zip64
    // end of central directory record 8 bytes
    // total number of disks           4 bytes

    final locPos = filePosition - zip64EocdLocatorSize;
    if (locPos < 0) {
      return;
    }
    final zip64 = input.subset(position: locPos, length: zip64EocdLocatorSize);

    var sig = zip64.readUint32();
    // If this isn't the signature we're looking for, nothing more to do.
    if (sig != zip64EocdLocatorSignature) {
      input.setPosition(ip);
      return;
    }

    final startZip64Disk = zip64.readUint32();
    var zip64DirOffset = zip64.readUint64() + _diskStart(input, startZip64Disk);
    /*final numZip64Disks =*/ zip64.readUint32();

    final before = locPos - zip64EocdSize;
    if (zip64DirOffset >= 0 &&
        zip64DirOffset < before &&
        !_signatureAt(input, zip64DirOffset, zip64EocdSignature) &&
        _signatureAt(input, before, zip64EocdSignature)) {
      zip64DirOffset = before;
    }
    if (!_signatureAt(input, zip64DirOffset, zip64EocdSignature)) {
      throw ArchiveException('Invalid zip64 end of central directory offset');
    }
    if (input.length < zip64EocdSize - 4) {
      input.setPosition(ip);
      return;
    }

    input.setPosition(zip64DirOffset);

    // Zip64 end of central directory record
    // signature                       4 bytes  (0x06064b50)
    // size of zip64 end of central
    // directory record                8 bytes
    // version made by                 2 bytes
    // version needed to extract       2 bytes
    // number of this disk             4 bytes
    // number of the disk with the
    // start of the central directory  4 bytes
    // total number of entries in the
    // central directory on this disk  8 bytes
    // total number of entries in the
    // central directory               8 bytes
    // size of the central directory   8 bytes
    // offset of start of central
    // directory with respect to
    // the starting disk number        8 bytes
    // zip64 extensible data sector    (variable size)
    sig = input.readUint32();
    if (sig != zip64EocdSignature) {
      input.setPosition(ip);
      return;
    }

    /*final zip64EOCDSize =*/ input.readUint64();
    input.readUint16(); // zip64Version
    input.readUint16(); // zip64VersionNeeded
    final zip64DiskNumber = input.readUint32();
    final zip64StartDisk = input.readUint32();
    final zip64NumEntriesOnDisk = input.readUint64();
    final zip64NumEntries = input.readUint64();
    final dirSize = input.readUint64();
    final dirOffset = input.readUint64();

    numberOfThisDisk = zip64DiskNumber;
    diskWithTheStartOfTheCentralDirectory = zip64StartDisk;
    totalCentralDirectoryEntriesOnThisDisk = zip64NumEntriesOnDisk;
    totalCentralDirectoryEntries = zip64NumEntries;
    centralDirectorySize = dirSize;
    centralDirectoryOffset = dirOffset;

    input.setPosition(ip);
  }

  int _findSignature(InputStream input) {
    const signatureSize = 4;
    // Trailing bytes have no fixed limit in ZIPs accepted by this decoder.
    final lastCandidate = input.totalLength - eocdSize;
    if (lastCandidate < 0) {
      return -1;
    }

    // Preserve the input's read position, including if an archive is invalid.
    final pos = input.position;
    try {
      // 1 KB at a time while a comment could still reach the end of the file,
      // so a zip that ends with its record costs one small read. Past that
      // only bytes after the zip, or a file that is no zip, are left, and the
      // chunk doubles up to 64 KB: 256 MB of a file with no record took 9.8 s
      // in 1 KB pieces
      const smallChunk = 1024;
      const largeChunk = 1 << 16;
      final commentReach = lastCandidate - 0xffff;
      var end = lastCandidate + signatureSize;
      var chunkSize = smallChunk;
      var fallback = -1;

      while (true) {
        final startPos = max(0, end - chunkSize);
        input.setPosition(startPos);
        final chunk = input.readBytes(end - startPos).toUint8List();
        for (var chunkPos = chunk.length - signatureSize;
            chunkPos >= 0;
            --chunkPos) {
          // The signature 0x06054b50 as it is stored
          if (chunk[chunkPos] != 0x50 ||
              chunk[chunkPos + 1] != 0x4b ||
              chunk[chunkPos + 2] != 0x05 ||
              chunk[chunkPos + 3] != 0x06) {
            continue;
          }
          final candidate = startPos + chunkPos;
          fallback = fallback < 0 ? candidate : fallback;

          // An EOCD-shaped byte sequence may also occur inside the archive
          // comment. Prefer the candidate whose comment reaches EOF exactly.
          // Keep the latest candidate as a compatibility fallback for ZIPs
          // with trailing junk or a truncated archive comment.
          input.setPosition(candidate + 20);
          final commentLength = input.readUint16();
          if (candidate + eocdSize + commentLength == input.totalLength) {
            return candidate;
          }
        }
        // Earlier records cannot reach EOF once their maximum comment is past.
        if (startPos <= commentReach) {
          if (fallback >= 0) {
            return fallback;
          }
          chunkSize = min(chunkSize * 2, largeChunk);
        }
        if (startPos == 0) {
          break;
        }
        // Chunks overlap by three bytes, for a signature that straddles two
        end = startPos + signatureSize - 1;
      }
      return fallback;
    } finally {
      input.setPosition(pos);
    }
  }
}
