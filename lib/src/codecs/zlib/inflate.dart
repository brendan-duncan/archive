import 'dart:typed_data';

import '../../util/archive_exception.dart';
import '../../util/decode_guard.dart';
import '../../util/input_memory_stream.dart';
import '../../util/input_stream.dart';
import '../../util/output_memory_stream.dart';
import '../../util/output_stream.dart';
import '_huffman_table.dart';

/// Dart implementation of the ZLib inflate decompression algorithm,
/// used by [ZLibEncoder] and [GZipEncoder]. This is used to decompress
/// data that was previously compressed by the [Deflate] algorithm.
class Inflate {
  InputStream? _input;
  InputStream? _nextInput;
  OutputStream _output;
  OutputStream? _sink;
  final bool _throwOnError;
  bool _finished = false;

  bool get isFinished => _finished;

  /// Decompress the given [bytes].
  /// If [output] is provided, the decompressed data will be written to that,
  /// otherwise the decompressed data can be gotten from the [getBytes] method.
  /// If [uncompressedSize] is provided and [output] is not, then the
  /// internal memory buffer will be pre-allocated to that size, reducing the
  /// need to grow the uncompressed data buffer.
  ///
  /// {@template archive.inflate_dictionary}
  /// [dictionary] is the preset dictionary the data was compressed with. Its
  /// last 32 KB are used.
  /// {@endtemplate}
  Inflate(List<int> bytes,
      {OutputStream? output,
      int? uncompressedSize,
      bool throwOnError = false,
      List<int>? dictionary})
      : _input = InputMemoryStream(bytes),
        _output = output ?? OutputMemoryStream(size: uncompressedSize),
        _throwOnError = throwOnError {
    _setDictionary(dictionary);
    _inflate();
  }

  /// Decompress the given [input] InputStream.
  /// If [output] is provided, the decompressed data will be written to that,
  /// otherwise the decompressed data can be gotten from the [getBytes] method.
  /// If [input] is null, then data will not start being decompressed
  /// immediately. Instead, you can call the [addBytes] or [addStream] method
  /// to add compressed byte chunks to be decompressed, allowing the compressed
  /// data to be streamed in without being stored entirely in memory.
  ///
  /// {@macro archive.inflate_dictionary}
  Inflate.stream(this._input,
      {OutputStream? output,
      int? uncompressedSize,
      bool throwOnError = false,
      List<int>? dictionary})
      : _output = output ?? OutputMemoryStream(size: uncompressedSize),
        _throwOnError = throwOnError {
    _setDictionary(dictionary);
    _inflate();
  }

  /// Set up to decompress [input] into [output] a block at a time with
  /// [inflateBlock], rather than all at once.
  ///
  /// {@macro archive.inflate_dictionary}
  Inflate.lazy(this._input, {OutputStream? output, List<int>? dictionary})
      : _output = output ?? OutputMemoryStream(),
        _throwOnError = false {
    _setDictionary(dictionary);
  }

  Uint8List? _dictionary;

  // Where in [_output] the data begins that the dictionary comes right before
  int _dataStart = 0;

  void _setDictionary(List<int>? dictionary) {
    if (dictionary == null || dictionary.isEmpty) {
      return;
    }
    final length = dictionary.length;
    _dictionary = Uint8List.fromList(
        length > _window ? dictionary.sublist(length - _window) : dictionary);
    _dataStart = _output.length;
  }

  /// Writes a match that begins in the dictionary, and may run on into the
  /// data after it. Returns false if it begins before the dictionary.
  bool _copyFromDictionary(int distance, int count) {
    final dictionary = _dictionary;
    final back = distance - (_output.length - _dataStart);
    if (dictionary == null || distance < 1 || back > dictionary.length) {
      return false;
    }
    final from = dictionary.length - back;
    final part = count < back ? count : back;
    _output.writeBytes(Uint8List.sublistView(dictionary, from, from + part));
    if (count > part) {
      _output.writeBackReference(distance, count - part);
    }
    return true;
  }

  /// Decompresses the next deflate block. Returns false once the final block
  /// has been decompressed. Throws an [ArchiveException] if the data is
  /// malformed or ends early.
  bool inflateBlock() {
    final bool more;
    try {
      more = _parseBlock();
    } on RangeError {
      throw ArchiveException('Invalid deflate data');
    }
    if (!more && !_finished) {
      throw ArchiveException('Invalid deflate data');
    }
    return more;
  }

  /// Add compressed data to be decompressed.
  void addStream(InputStream stream) {
    if (_input != null) {
      _input!.setPosition(_blockPos);
      if (_input!.isEOS) {
        _input = stream;
      } else {
        _nextInput = stream;
      }
    } else {
      _input = stream;
    }

    while (_inflateNext()) {}
  }

  /// Add compressed data to be decompressed.
  void addBytes(List<int> bytes) => addStream(InputMemoryStream(bytes));

  InputStream? get _inputStream {
    if (_input == null && _nextInput != null) {
      _input = _nextInput;
      _nextInput = null;
      return _input;
    }
    if (_input == null) {
      return _input;
    }
    if (_input!.isEOS && _nextInput != null) {
      _input = _nextInput;
    }
    return _input;
  }

  bool _inflateNext() {
    _bitBuffer = 0;
    _bitBufferLen = 0;
    if (_output is OutputMemoryStream) {
      _output.clear();
      _dataStart = 0;
    }

    final input = _inputStream;
    if (input == null || _input!.isEOS) {
      return false;
    }

    try {
      if (input is InputMemoryStream) {
        _blockPos = input.position;
      }
      _parseBlock();
      // If it didn't finish reading the block, it will have thrown an exception
      _blockPos = 0;
      if (_output is OutputMemoryStream) {
        // Cleared before the next block, which the dictionary is not right
        // before
        _dictionary = null;
      }
    } catch (e) {
      if (!isDecodeDataError(e)) {
        rethrow;
      }
      return false;
    }

    return true;
  }

  /// Get the decompressed data.
  Uint8List getBytes() => _output.getBytes();

  void _inflate() {
    _bitBuffer = 0;
    _bitBufferLen = 0;
    if (_inputStream == null) {
      return;
    }

    final sink = _output;
    if (sink is! OutputMemoryStream) {
      _sink = sink;
      _output = OutputMemoryStream();
      _dataStart = 0;
    }
    try {
      while (!_inputStream!.isEOS) {
        if (!_parseBlock()) {
          return;
        }
        _drain(_window);
      }
    } finally {
      _drain(0);
      _output = sink;
      _sink = null;
    }
  }

  static const _window = 32768;

  void _drain(int keep) {
    final sink = _sink;
    if (sink == null) {
      return;
    }
    final buffer = _output as OutputMemoryStream;
    final length = buffer.length;
    if (length - keep < (keep == 0 ? 1 : 1024 * 1024)) {
      return;
    }
    final bytes = buffer.getBytes();
    sink.writeBytes(Uint8List.sublistView(bytes, 0, length - keep));
    _output = OutputMemoryStream(size: 2 * 1024 * 1024)
      ..writeBytes(Uint8List.sublistView(bytes, length - keep));
  }

  /// Parse deflated block.  Returns true if there is more to read, false
  /// if we're done.
  bool _parseBlock() {
    final input = _inputStream;
    if (input == null || input.isEOS) {
      return false;
    }

    // Each block has a 3-bit header
    final blockHeader = _readBits(3);

    // BFINAL (is this the final block)?
    final finalBlock = (blockHeader & 0x1) != 0;

    // BTYPE (the type of block)
    final blockType = blockHeader >> 1;
    switch (blockType) {
      case 0: // Uncompressed block
        if (_parseUncompressedBlock() == -1) {
          return false;
        }
        break;
      case 1: // Fixed huffman block
        if (_parseFixedHuffmanBlock() == -1) {
          return false;
        }
        break;
      case 2: // Dynamic huffman block
        if (_parseDynamicHuffmanBlock() == -1) {
          return false;
        }
        break;
      default:
        return false;
    }

    if (finalBlock) {
      _finished = true;
    }

    // Continue while not the final block
    return !finalBlock;
  }

  // Read a number of bits from the input stream.
  int _readBits(int length) {
    if (length == 0) {
      return 0;
    }

    // not enough buffer
    while (_bitBufferLen < length) {
      if (_inputStream!.isEOS) {
        return -1;
      }

      // input byte
      final octet = _inputStream!.readByte();

      // concat octet
      _bitBuffer |= octet << _bitBufferLen;
      _bitBufferLen += 8;
    }

    // output byte
    final octet = _bitBuffer & ((1 << length) - 1);
    _bitBuffer >>= length;
    _bitBufferLen -= length;

    return octet;
  }

  /// Read huffman code using [table].
  int _readCodeByTable(HuffmanTable table) {
    final codeTable = table.table;
    final maxCodeLength = table.maxCodeLength;

    // Not enough buffer
    while (_bitBufferLen < maxCodeLength) {
      if (_inputStream!.isEOS) {
        break;
      }

      final octet = _inputStream!.readByte();

      _bitBuffer |= octet << _bitBufferLen;
      _bitBufferLen += 8;
    }

    // read max length
    final codeWithLength = codeTable[_bitBuffer & ((1 << maxCodeLength) - 1)];
    final codeLength = codeWithLength >> 16;
    // An entry no code was assigned to: the code is incomplete, which is
    // damage. Consuming no bits, it would otherwise be read again forever
    if (codeLength == 0 || codeLength > _bitBufferLen) {
      return -1;
    }

    _bitBuffer >>= codeLength;
    _bitBufferLen -= codeLength;

    return codeWithLength & 0xffff;
  }

  int _parseUncompressedBlock() {
    // skip buffered header bits
    _bitBuffer = 0;
    _bitBufferLen = 0;

    final len = _readBits(16);
    final nlen = _readBits(16) ^ 0xffff;

    // Make sure the block size checksum is valid.
    if (len != nlen) {
      return -1;
    }

    // check size
    if (len > _inputStream!.length) {
      return -1;
    }

    final bytes = _inputStream!.readBytes(len);
    _output.writeStream(bytes);
    return 0;
  }

  int _parseFixedHuffmanBlock() =>
      _decodeHuffman(_fixedLiteralLengthTable, _fixedDistanceTable);

  int _parseDynamicHuffmanBlock() {
    // number of literal and length codes.
    var numLitLengthCodes = _readBits(5);
    if (numLitLengthCodes == -1) {
      return -1;
    }
    numLitLengthCodes += 257;
    if (numLitLengthCodes > 286) {
      return -1;
    }
    // number of distance codes.
    var numDistanceCodes = _readBits(5);
    if (numDistanceCodes == -1) {
      return -1;
    }
    numDistanceCodes += 1;
    if (numDistanceCodes > 32) {
      return -1;
    }
    // number of code lengths.
    var numCodeLengths = _readBits(4);
    if (numCodeLengths == -1) {
      return -1;
    }
    numCodeLengths += 4;
    if (numCodeLengths > 19) {
      return -1;
    }

    // decode code lengths
    final codeLengths = Uint8List(_order.length);
    for (var i = 0; i < numCodeLengths; ++i) {
      final len = _readBits(3);
      if (len == -1) {
        return -1;
      }
      codeLengths[_order[i]] = len;
    }

    final codeLengthsTable = _table(codeLengths, codeLengthCodes: true);
    if (codeLengthsTable == null) {
      return -1;
    }

    final litLenDistLengths = Uint8List(numLitLengthCodes + numDistanceCodes);

    // literal and length code
    final litlenLengths =
        Uint8List.view(litLenDistLengths.buffer, 0, numLitLengthCodes);

    // distance code
    final distLengths = Uint8List.view(
        litLenDistLengths.buffer, numLitLengthCodes, numDistanceCodes);

    if (_decode(
            litLenDistLengths.length, codeLengthsTable, litLenDistLengths) ==
        -1) {
      return -1;
    }

    final litLen = _table(litlenLengths);
    final dist = litLen == null ? null : _table(distLengths);
    if (litLen == null || dist == null) {
      return -1;
    }
    return _decodeHuffman(litLen, dist);
  }

  HuffmanTable? _table(List<int> lengths, {bool codeLengthCodes = false}) {
    try {
      return HuffmanTable(lengths, codeLengthCodes: codeLengthCodes);
    } on FormatException {
      if (_throwOnError) {
        rethrow;
      }
      return null;
    }
  }

  int _decodeHuffman(HuffmanTable litLen, HuffmanTable dist) {
    while (true) {
      final code = _readCodeByTable(litLen);
      if (code < 0 || code > 285) {
        return -1;
      }

      // 256 - End of Huffman block
      if (code == 256) {
        break;
      }

      // [0, 255] - Literal
      if (code < 256) {
        final byte = code & 0xff;
        _output.writeByte(byte);
        continue;
      }

      // [257, 285] Dictionary Lookup
      // length code
      final ti = code - 257;

      final lengthExtra = _readBits(_lengthExtraTable[ti]);
      if (lengthExtra < 0) {
        return -1;
      }
      var codeLength = _lengthCodeTable[ti] + lengthExtra;

      // distance code
      final distCode = _readCodeByTable(dist);
      if (distCode < 0 || distCode > 29) {
        return -1;
      }
      final distanceExtra = _readBits(_distExtraTable[distCode]);
      if (distanceExtra < 0) {
        return -1;
      }
      final distance = _distCodeTable[distCode] + distanceExtra;
      // A match can only reach back into what has been written, or into the
      // dictionary before it. Further is damage, and would index behind the
      // output, or with a distance of zero never finish
      if (distance < 1 || distance > _output.length - _dataStart) {
        if (!_copyFromDictionary(distance, codeLength)) {
          return -1;
        }
        continue;
      }

      // lz77 decode
      _output.writeBackReference(distance, codeLength);
    }

    while (_bitBufferLen >= 8) {
      _bitBufferLen -= 8;
      _inputStream!.rewind();
    }

    return 0;
  }

  int _decode(int num, HuffmanTable table, Uint8List codeLengths) {
    var prev = 0;
    var i = 0;
    while (i < num) {
      final code = _readCodeByTable(table);
      if (code == -1) {
        return -1;
      }
      switch (code) {
        case 16:
          // Repeat last code
          if (i == 0) {
            return -1;
          }
          var repeat = _readBits(2);
          if (repeat == -1) {
            return -1;
          }
          repeat += 3;
          if (i + repeat > num) {
            return -1;
          }
          while (repeat-- > 0) {
            codeLengths[i++] = prev;
          }
          break;
        case 17:
          // Repeat 0
          var repeat = _readBits(3);
          if (repeat == -1) {
            return -1;
          }
          repeat += 3;
          if (i + repeat > num) {
            return -1;
          }
          while (repeat-- > 0) {
            codeLengths[i++] = 0;
          }
          prev = 0;
          break;
        case 18:
          // Repeat lots of 0s.
          var repeat = _readBits(7);
          if (repeat == -1) {
            return -1;
          }
          repeat += 11;
          // A run past the end of the lengths is damage, and would index
          // past the array
          if (i + repeat > num) {
            return -1;
          }
          while (repeat-- > 0) {
            codeLengths[i++] = 0;
          }
          prev = 0;
          break;
        default: // [0, 15]
          // Literal bitlength for this code.
          if (code < 0 || code > 15) {
            return -1;
          }
          codeLengths[i++] = code;
          prev = code;
          break;
      }
    }

    return 0;
  }

  int _bitBuffer = 0;
  int _bitBufferLen = 0;
  int _blockPos = 0;

  /// Fixed huffman length code table
  static const _fixedLiteralLengths = <int>[
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    9,
    7,
    7,
    7,
    7,
    7,
    7,
    7,
    7,
    7,
    7,
    7,
    7,
    7,
    7,
    7,
    7,
    7,
    7,
    7,
    7,
    7,
    7,
    7,
    7,
    8,
    8,
    8,
    8,
    8,
    8,
    8,
    8
  ];
  static final HuffmanTable _fixedLiteralLengthTable =
      HuffmanTable(_fixedLiteralLengths);

  /// Fixed huffman distance code table
  static const _fixedDistanceTableData = <int>[
    5,
    5,
    5,
    5,
    5,
    5,
    5,
    5,
    5,
    5,
    5,
    5,
    5,
    5,
    5,
    5,
    5,
    5,
    5,
    5,
    5,
    5,
    5,
    5,
    5,
    5,
    5,
    5,
    5,
    5,
    5,
    5
  ];
  static final HuffmanTable _fixedDistanceTable =
      HuffmanTable(_fixedDistanceTableData);

  /// Huffman order
  static const _order = <int>[
    16,
    17,
    18,
    0,
    8,
    7,
    9,
    6,
    10,
    5,
    11,
    4,
    12,
    3,
    13,
    2,
    14,
    1,
    15
  ];

  /// Huffman length code table.
  static const _lengthCodeTable = <int>[
    3,
    4,
    5,
    6,
    7,
    8,
    9,
    10,
    11,
    13,
    15,
    17,
    19,
    23,
    27,
    31,
    35,
    43,
    51,
    59,
    67,
    83,
    99,
    115,
    131,
    163,
    195,
    227,
    258
  ];

  /// Huffman length extra-bits table.
  static const _lengthExtraTable = <int>[
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    1,
    1,
    1,
    1,
    2,
    2,
    2,
    2,
    3,
    3,
    3,
    3,
    4,
    4,
    4,
    4,
    5,
    5,
    5,
    5,
    0,
    0,
    0
  ];

  /// Huffman dist code table.
  static const _distCodeTable = <int>[
    1,
    2,
    3,
    4,
    5,
    7,
    9,
    13,
    17,
    25,
    33,
    49,
    65,
    97,
    129,
    193,
    257,
    385,
    513,
    769,
    1025,
    1537,
    2049,
    3073,
    4097,
    6145,
    8193,
    12289,
    16385,
    24577
  ];

  /// Huffman dist extra-bits table.
  static const _distExtraTable = <int>[
    0,
    0,
    0,
    0,
    1,
    1,
    2,
    2,
    3,
    3,
    4,
    4,
    5,
    5,
    6,
    6,
    7,
    7,
    8,
    8,
    9,
    9,
    10,
    10,
    11,
    11,
    12,
    12,
    13,
    13
  ];
}
