import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

/// Supported packet capture binary container formats.
enum PcapFormat {
  classicMicrosecond,
  classicNanosecond,
  pcapNg,
  unknown,
}

/// Callback invoked when [StreamingPcapParser] detects a corrupt header,
/// invalid block length, or oversized record that causes stream desync.
typedef PcapDesyncCallback = void Function(
  String reason,
  int streamByteOffset,
);

typedef _PcapNgInterface = ({int linkType, int tsResolution, int snapLen});

/// Zero-copy representation of a captured frame parsed from `.pcap` or `.pcapng`.
class RawCapturedPacket {
  const RawCapturedPacket({
    required this.packetNo,
    required this.timestampUs,
    required this.capturedLength,
    required this.originalLength,
    required this.linkType,
    required this.fileByteOffset,
    required this.data,
  });

  /// 1-based packet sequence number within the capture.
  final int packetNo;

  /// Capture timestamp in microseconds since Unix epoch.
  final int timestampUs;

  /// Number of frame bytes captured in [data].
  final int capturedLength;

  /// Original wire length of the packet before any snaplen truncation.
  final int originalLength;

  /// PCAP link-layer header type (e.g. `1` = Ethernet, `113` = Linux SLL, `0` = Loopback, `101` = Raw IP).
  final int linkType;

  /// Byte offset of [data] within the source file or stream.
  final int fileByteOffset;

  /// Raw captured link-layer frame bytes.
  final Uint8List data;

  /// Local [DateTime] derived from [timestampUs].
  DateTime get timestamp => DateTime.fromMicrosecondsSinceEpoch(timestampUs);

  /// UTC [DateTime] derived from [timestampUs].
  DateTime get timestampUtc =>
      DateTime.fromMicrosecondsSinceEpoch(timestampUs, isUtc: true);

  @override
  String toString() =>
      'RawCapturedPacket(#$packetNo, tsUs: $timestampUs, capLen: $capturedLength, origLen: $originalLength, linkType: $linkType)';

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! RawCapturedPacket || runtimeType != other.runtimeType) {
      return false;
    }
    return packetNo == other.packetNo &&
        timestampUs == other.timestampUs &&
        capturedLength == other.capturedLength &&
        originalLength == other.originalLength &&
        linkType == other.linkType &&
        fileByteOffset == other.fileByteOffset &&
        _bytesEqual(data, other.data);
  }

  @override
  int get hashCode => Object.hash(
    packetNo,
    timestampUs,
    capturedLength,
    originalLength,
    linkType,
    fileByteOffset,
    Object.hashAll(data),
  );

  static bool _bytesEqual(Uint8List a, Uint8List b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// Binary reader for classic `.pcap` (microsecond & nanosecond, big-endian &
/// little-endian) and `.pcapng` (SHB, IDB, EPB, SPB) captures.
class PcapBinaryReader {
  static const int pcapMagicBe = 0xA1B2C3D4;
  static const int pcapMagicLe = 0xD4C3B2A1;
  static const int pcapNanoMagicBe = 0xA1B23C4D;
  static const int pcapNanoMagicLe = 0x4D3CB2A1;
  static const int pcapNgShb = 0x0A0D0D0A;
  static const int pcapNgByteOrder = 0x1A2B3C4D;

  static const int pcapNgIdb = 0x00000001;
  static const int pcapNgSpb = 0x00000003;
  static const int pcapNgEpb = 0x00000006;

  /// Mask stripping libpcap's upper 4 FCS-length flag bits from the classic
  /// link-layer header type field.
  static const int classicLinkTypeMask = 0x0FFFFFFF;

  /// Largest `rawTs` value that can be multiplied by `1_000_000` without
  /// overflowing a signed 64-bit integer (`0x7FFFFFFFFFFFFFFF ~/ 1_000_000`).
  static const int _maxSafeIntMulUs = 9223372036854;

  /// Detects the container format from the first 4+ header bytes.
  static PcapFormat detectFormat(Uint8List headerBytes) {
    if (headerBytes.length < 4) return PcapFormat.unknown;
    final bd = ByteData.sublistView(headerBytes, 0, 4);
    final magicBe = bd.getUint32(0, Endian.big);

    if (magicBe == pcapMagicBe || magicBe == pcapMagicLe) {
      return PcapFormat.classicMicrosecond;
    }
    if (magicBe == pcapNanoMagicBe || magicBe == pcapNanoMagicLe) {
      return PcapFormat.classicNanosecond;
    }
    if (magicBe == pcapNgShb) {
      return PcapFormat.pcapNg;
    }
    return PcapFormat.unknown;
  }

  /// Parses an in-memory buffer of PCAP or PCAPNG data using zero-copy slices.
  ///
  /// Throws a [FormatException] if the header magic is unrecognized or truncated.
  static List<RawCapturedPacket> parseBytes(Uint8List bytes) {
    final format = detectFormat(bytes);
    switch (format) {
      case PcapFormat.classicMicrosecond:
      case PcapFormat.classicNanosecond:
        return _parseClassicPcap(bytes, format == PcapFormat.classicNanosecond);
      case PcapFormat.pcapNg:
        return _parsePcapNg(bytes);
      case PcapFormat.unknown:
        throw const FormatException(
          'Unsupported or invalid PCAP/PCAPNG header format',
        );
    }
  }

  /// Safely parses an in-memory buffer, returning an empty list instead of
  /// throwing on invalid or truncated headers.
  static List<RawCapturedPacket> tryParseBytes(Uint8List bytes) {
    try {
      return parseBytes(bytes);
    } on FormatException {
      return const [];
    }
  }

  /// Synchronously reads and parses an entire `.pcap` or `.pcapng` file into
  /// memory. For large captures, prefer [readFile].
  static List<RawCapturedPacket> parseFile(File file) {
    final bytes = file.readAsBytesSync();
    return parseBytes(bytes);
  }

  /// Asynchronously reads and parses an entire `.pcap` or `.pcapng` file into
  /// memory. For large captures, prefer [readFile].
  static Future<List<RawCapturedPacket>> parseFileAsync(File file) async {
    final bytes = await file.readAsBytes();
    return parseBytes(bytes);
  }

  /// Incrementally streams packets from a `.pcap` or `.pcapng` [file] using
  /// [RandomAccessFile] in fixed-size chunks, avoiding loading large captures
  /// wholly into memory.
  static Stream<RawCapturedPacket> readFile(
    File file, {
    int chunkSize = 65536,
    int? maxPacketSize,
    bool fallbackTimestampToNow = false,
    PcapDesyncCallback? onDesync,
  }) async* {
    if (chunkSize <= 0) {
      throw ArgumentError.value(chunkSize, 'chunkSize', 'must be positive');
    }
    final parser = StreamingPcapParser(
      maxPacketSize: maxPacketSize,
      fallbackTimestampToNow: fallbackTimestampToNow,
      onDesync: onDesync,
    );
    final raf = await file.open(mode: FileMode.read);
    try {
      while (true) {
        final chunk = await raf.read(chunkSize);
        if (chunk.isEmpty) break;
        final packets = parser.appendChunk(chunk);
        for (final packet in packets) {
          yield packet;
        }
        if (parser.isDesynced) break;
      }
    } finally {
      await raf.close();
    }
  }

  /// Incrementally parses a chunked byte stream of PCAP or PCAPNG data.
  static Stream<RawCapturedPacket> parseStream(
    Stream<List<int>> byteStream, {
    int? maxPacketSize,
    bool fallbackTimestampToNow = false,
    PcapDesyncCallback? onDesync,
  }) async* {
    final parser = StreamingPcapParser(
      maxPacketSize: maxPacketSize,
      fallbackTimestampToNow: fallbackTimestampToNow,
      onDesync: onDesync,
    );
    await for (final chunk in byteStream) {
      final packets = parser.appendChunk(chunk);
      for (final packet in packets) {
        yield packet;
      }
    }
  }

  static List<RawCapturedPacket> _parseClassicPcap(
    Uint8List bytes,
    bool isNano,
  ) {
    if (bytes.length < 24) {
      throw const FormatException('File too short for PCAP global header');
    }
    final bd = ByteData.sublistView(bytes);
    final magic = bd.getUint32(0, Endian.big);
    final endian = (magic == pcapMagicBe || magic == pcapNanoMagicBe)
        ? Endian.big
        : Endian.little;

    final linkType = bd.getUint32(20, endian) & classicLinkTypeMask;
    var offset = 24;
    var packetNo = 1;
    final packets = <RawCapturedPacket>[];

    while (offset + 16 <= bytes.length) {
      final tsSec = bd.getUint32(offset, endian);
      final tsFraction = bd.getUint32(offset + 4, endian);
      final inclLen = bd.getUint32(offset + 8, endian);
      final origLen = bd.getUint32(offset + 12, endian);
      offset += 16;

      if (offset + inclLen > bytes.length) {
        break; // Truncated final packet
      }

      final timestampUs = isNano
          ? (tsSec * 1000000) + (tsFraction ~/ 1000)
          : (tsSec * 1000000) + tsFraction;

      final packetData = Uint8List.sublistView(bytes, offset, offset + inclLen);
      packets.add(
        RawCapturedPacket(
          packetNo: packetNo++,
          timestampUs: timestampUs,
          capturedLength: inclLen,
          originalLength: origLen,
          linkType: linkType,
          fileByteOffset: offset,
          data: packetData,
        ),
      );

      offset += inclLen;
    }

    return packets;
  }

  static List<RawCapturedPacket> _parsePcapNg(Uint8List bytes) {
    var offset = 0;
    var packetNo = 1;
    var currentEndian = Endian.little;
    final interfaces = <_PcapNgInterface>[];
    final packets = <RawCapturedPacket>[];

    while (offset + 8 <= bytes.length) {
      var bd = ByteData.sublistView(bytes, offset, offset + 8);
      var blockType = bd.getUint32(0, currentEndian);
      var blockTotalLength = bd.getUint32(4, currentEndian);

      if (blockType == pcapNgShb) {
        if (offset + 12 > bytes.length) break;
        final bom = ByteData.sublistView(
          bytes,
          offset + 8,
          offset + 12,
        ).getUint32(0, Endian.big);
        currentEndian = bom == pcapNgByteOrder ? Endian.big : Endian.little;
        bd = ByteData.sublistView(bytes, offset, offset + 8);
        blockType = bd.getUint32(0, currentEndian);
        blockTotalLength = bd.getUint32(4, currentEndian);
        interfaces.clear();
      }

      if (blockTotalLength < 12 || offset + blockTotalLength > bytes.length) {
        break; // Corrupted or truncated block
      }

      final blockBd = ByteData.sublistView(
        bytes,
        offset,
        offset + blockTotalLength,
      );

      if (blockType == pcapNgIdb) {
        final iface = _parseIdbBlock(blockBd, blockTotalLength, currentEndian);
        if (iface != null) {
          interfaces.add(iface);
        }
      } else if (blockType == pcapNgEpb) {
        final packet = _parseEpbBlock(
          sourceBytes: bytes,
          blockBd: blockBd,
          blockOffset: offset,
          blockTotalLength: blockTotalLength,
          endian: currentEndian,
          interfaces: interfaces,
          packetNo: packetNo,
          fileOffsetBase: 0,
        );
        if (packet != null) {
          packets.add(packet);
          packetNo++;
        }
      } else if (blockType == pcapNgSpb) {
        final packet = _parseSpbBlock(
          sourceBytes: bytes,
          blockBd: blockBd,
          blockOffset: offset,
          blockTotalLength: blockTotalLength,
          endian: currentEndian,
          interfaces: interfaces,
          packetNo: packetNo,
          fileOffsetBase: 0,
        );
        if (packet != null) {
          packets.add(packet);
          packetNo++;
        }
      }

      final paddedBlockLen = (blockTotalLength + 3) & ~3;
      offset += paddedBlockLen;
    }

    return packets;
  }

  static _PcapNgInterface? _parseIdbBlock(
    ByteData blockBd,
    int blockTotalLength,
    Endian endian,
  ) {
    if (blockTotalLength < 16) return null;
    final idbLinkType = blockBd.getUint16(8, endian);
    final idbSnapLen = blockBd.getUint32(12, endian);
    var idbTsResolution = 1000000; // Default microsecond resolution (10^-6)

    var optOffset = 16;
    while (optOffset + 4 <= blockTotalLength - 4) {
      final optCode = blockBd.getUint16(optOffset, endian);
      final optLen = blockBd.getUint16(optOffset + 2, endian);
      final optValOffset = optOffset + 4;
      if (optCode == 0) break; // End of options
      if (optCode == 9 &&
          optLen >= 1 &&
          optValOffset + optLen <= blockTotalLength - 4) {
        // if_tsresol
        final resolCode = blockBd.getUint8(optValOffset);
        final isPowerOfTwo = (resolCode & 0x80) != 0;
        final val = resolCode & 0x7F;
        if (isPowerOfTwo) {
          if (val < 63) {
            idbTsResolution = 1 << val;
          }
        } else {
          if (val <= 18) {
            var r = 1;
            for (var i = 0; i < val; i++) {
              r *= 10;
            }
            idbTsResolution = r;
          }
        }
      }
      final paddedLen = (optLen + 3) & ~3;
      optOffset += 4 + paddedLen;
    }

    return (
      linkType: idbLinkType,
      tsResolution: idbTsResolution,
      snapLen: idbSnapLen,
    );
  }

  static int _computeEpbTimestampUs(int tsHigh, int tsLow, int tsResolution) {
    // Fast path using 64-bit signed int arithmetic (avoids BigInt allocations)
    // whenever the 64-bit unsigned timestamp fits in 63 bits.
    if (tsHigh < 0x80000000) {
      final rawTs = (tsHigh << 32) | tsLow;
      if (tsResolution == 1000000 || tsResolution <= 0) {
        return rawTs;
      }
      if (tsResolution == 1000000000) {
        return rawTs ~/ 1000;
      }
      if (rawTs <= _maxSafeIntMulUs) {
        return (rawTs * 1000000) ~/ tsResolution;
      }
    }

    // Overflow-safe fallback for timestamps >= 2^63 or unusual resolutions.
    final rawTs = (BigInt.from(tsHigh) << 32) | BigInt.from(tsLow);
    if (tsResolution == 1000000 || tsResolution <= 0) {
      return rawTs.toInt();
    }
    if (tsResolution == 1000000000) {
      return (rawTs ~/ BigInt.from(1000)).toInt();
    }
    return ((rawTs * BigInt.from(1000000)) ~/ BigInt.from(tsResolution))
        .toInt();
  }

  static RawCapturedPacket? _parseEpbBlock({
    required Uint8List sourceBytes,
    required ByteData blockBd,
    required int blockOffset,
    required int blockTotalLength,
    required Endian endian,
    required List<_PcapNgInterface> interfaces,
    required int packetNo,
    required int fileOffsetBase,
    bool copyPacketData = false,
  }) {
    if (blockTotalLength < 32) return null;
    final ifId = blockBd.getUint32(8, endian);
    final iface = ifId < interfaces.length
        ? interfaces[ifId]
        : (linkType: 1, tsResolution: 1000000, snapLen: 0);
    final tsHigh = blockBd.getUint32(12, endian);
    final tsLow = blockBd.getUint32(16, endian);
    final capLen = blockBd.getUint32(20, endian);
    final origLen = blockBd.getUint32(24, endian);

    final timestampUs = _computeEpbTimestampUs(
      tsHigh,
      tsLow,
      iface.tsResolution,
    );

    final dataOffset = blockOffset + 28;
    if (dataOffset + capLen > blockOffset + blockTotalLength - 4 ||
        dataOffset + capLen > sourceBytes.length) {
      return null;
    }

    final Uint8List packetData;
    if (copyPacketData) {
      packetData = Uint8List(capLen)
        ..setRange(0, capLen, sourceBytes, dataOffset);
    } else {
      packetData = Uint8List.sublistView(
        sourceBytes,
        dataOffset,
        dataOffset + capLen,
      );
    }

    return RawCapturedPacket(
      packetNo: packetNo,
      timestampUs: timestampUs,
      capturedLength: capLen,
      originalLength: origLen,
      linkType: iface.linkType,
      fileByteOffset: fileOffsetBase + dataOffset,
      data: packetData,
    );
  }

  static RawCapturedPacket? _parseSpbBlock({
    required Uint8List sourceBytes,
    required ByteData blockBd,
    required int blockOffset,
    required int blockTotalLength,
    required Endian endian,
    required List<_PcapNgInterface> interfaces,
    required int packetNo,
    required int fileOffsetBase,
    bool copyPacketData = false,
  }) {
    if (blockTotalLength < 16) return null;
    final iface = interfaces.isNotEmpty
        ? interfaces[0]
        : (linkType: 1, tsResolution: 1000000, snapLen: 0);
    final origLen = blockBd.getUint32(8, endian);
    final maxBlockDataLen = blockTotalLength - 16;
    final logicalCapLen = (iface.snapLen > 0 && iface.snapLen < origLen)
        ? iface.snapLen
        : origLen;
    final capLen = logicalCapLen < maxBlockDataLen
        ? logicalCapLen
        : maxBlockDataLen;
    final dataOffset = blockOffset + 12;
    if (capLen < 0 ||
        dataOffset + capLen > blockOffset + blockTotalLength - 4 ||
        dataOffset + capLen > sourceBytes.length) {
      return null;
    }

    final Uint8List packetData;
    if (copyPacketData) {
      packetData = Uint8List(capLen)
        ..setRange(0, capLen, sourceBytes, dataOffset);
    } else {
      packetData = Uint8List.sublistView(
        sourceBytes,
        dataOffset,
        dataOffset + capLen,
      );
    }

    return RawCapturedPacket(
      packetNo: packetNo,
      timestampUs: 0,
      capturedLength: capLen,
      originalLength: origLen,
      linkType: iface.linkType,
      fileByteOffset: fileOffsetBase + dataOffset,
      data: packetData,
    );
  }
}

/// Incremental chunk parser for streaming `.pcap` and `.pcapng` bytes
/// (e.g. from live `tcpdump -w -` / `tshark -w -` / `dumpcap -w -` stdout).
///
/// Backed by a compacting [Uint8List] buffer with zero-copy [ByteData] header
/// views. When a corrupt header or oversized record is encountered, marks
/// [isDesynced], increments [desyncCount], and invokes [onDesync] so callers
/// can restart the capture cleanly instead of hanging silently.
class StreamingPcapParser {
  StreamingPcapParser({
    int? maxPacketSize,
    this.fallbackTimestampToNow = false,
    this.onDesync,
  }) : _configuredMaxPacketSize = maxPacketSize;

  /// Fallback maximum single frame payload (1 MiB) used when no explicit
  /// [maxPacketSize] is passed and the capture header reports `snaplen == 0`.
  static const int defaultMaxPacketSize = 1024 * 1024;

  /// Upper bound applied to header-derived snaplen limits (16 MiB) so a
  /// malformed header cannot trigger unbounded allocations.
  static const int maxAutomaticPacketSize = 16 * 1024 * 1024;

  static const int _initialBufferCapacity = 4096;
  static const int _shrinkThreshold = 1024 * 1024;

  final int? _configuredMaxPacketSize;
  final bool fallbackTimestampToNow;

  /// Optional callback invoked whenever the parser detects a stream desync.
  final PcapDesyncCallback? onDesync;

  Uint8List _buffer = Uint8List(0);
  int _readPos = 0;
  int _writePos = 0;
  int _baseOffset = 0;

  PcapFormat _format = PcapFormat.unknown;
  bool _classicHeaderParsed = false;
  Endian _endian = Endian.little;
  int _linkType = 1;
  int? _classicSnapLen;
  int _ngMaxSnapLen = 0;
  int _packetNo = 1;
  final List<_PcapNgInterface> _ngInterfaces = [];

  bool _isDesynced = false;
  int _desyncCount = 0;
  String? _lastDesyncReason;

  /// Detected stream format (`unknown` until at least 4 header bytes arrive).
  PcapFormat get detectedFormat => _format;

  /// Total number of packets emitted so far since instantiation or last [reset].
  int get packetsParsed => _packetNo - 1;

  /// Effective maximum accepted packet payload length in bytes.
  ///
  /// Uses the explicitly configured `maxPacketSize` if provided; otherwise
  /// derives the cap from the classic PCAP header `snaplen` or PCAPNG IDB
  /// `snapLen` (clamped to [maxAutomaticPacketSize]), falling back to
  /// [defaultMaxPacketSize].
  int get maxPacketSize {
    final configured = _configuredMaxPacketSize;
    if (configured != null) return configured;
    if (_format == PcapFormat.pcapNg) {
      return _ngMaxSnapLen > 0 ? _ngMaxSnapLen : defaultMaxPacketSize;
    }
    return _classicSnapLen ?? defaultMaxPacketSize;
  }

  /// Whether the parser encountered a corrupt record or framing error and
  /// stopped parsing until [reset] is called.
  bool get isDesynced => _isDesynced;

  /// Number of desync events observed since instantiation or last [reset].
  int get desyncCount => _desyncCount;

  /// Human-readable description of the most recent desync, or `null` if synced.
  String? get lastDesyncReason => _lastDesyncReason;

  int get _available => _writePos - _readPos;

  void _appendBytes(List<int> chunk) {
    final needed = chunk.length;
    if (needed == 0) return;

    if (_writePos + needed > _buffer.length) {
      final avail = _available;
      if (avail + needed <= _buffer.length) {
        // Enough room after shifting unread bytes to index 0.
        if (avail > 0) {
          _buffer.setRange(0, avail, _buffer, _readPos);
        }
        _baseOffset += _readPos;
        _readPos = 0;
        _writePos = avail;
      } else {
        var newCap = _buffer.isEmpty
            ? _initialBufferCapacity
            : _buffer.length * 2;
        final requiredCap = avail + needed;
        while (newCap < requiredCap) {
          newCap *= 2;
        }
        final next = Uint8List(newCap);
        if (avail > 0) {
          next.setRange(0, avail, _buffer, _readPos);
        }
        _buffer = next;
        _baseOffset += _readPos;
        _readPos = 0;
        _writePos = avail;
      }
    }

    _buffer.setRange(_writePos, _writePos + needed, chunk);
    _writePos += needed;
  }

  /// Feeds a new chunk of bytes and returns any complete [RawCapturedPacket]s parsed.
  ///
  /// Once [isDesynced] becomes `true`, subsequent chunks are discarded until
  /// [reset] is called so callers never receive garbage frames parsed from
  /// arbitrary mid-packet offsets.
  List<RawCapturedPacket> appendChunk(List<int> chunk) {
    if (chunk.isEmpty) return const [];
    if (_isDesynced) {
      _baseOffset += chunk.length;
      return const [];
    }

    _appendBytes(chunk);
    final results = <RawCapturedPacket>[];

    if (_format == PcapFormat.unknown) {
      if (_available < 4) return results;
      final magicView = Uint8List.sublistView(_buffer, _readPos, _readPos + 4);
      _format = PcapBinaryReader.detectFormat(magicView);
      if (_format == PcapFormat.unknown) {
        _reportDesync('Unrecognized PCAP/PCAPNG header magic');
        return results;
      }
    }

    if (_format == PcapFormat.pcapNg) {
      _drainPcapNg(results);
    } else {
      _drainClassicPcap(results);
    }

    _compactBufferIfNeeded();
    return results;
  }

  void _drainClassicPcap(List<RawCapturedPacket> results) {
    if (!_classicHeaderParsed) {
      if (_available < 24) return;
      final bd = ByteData.sublistView(_buffer, _readPos, _readPos + 24);
      final magic = bd.getUint32(0, Endian.big);

      if (magic == PcapBinaryReader.pcapMagicBe ||
          magic == PcapBinaryReader.pcapNanoMagicBe) {
        _endian = Endian.big;
      } else {
        _endian = Endian.little;
      }

      final snapLen = bd.getUint32(16, _endian);
      if (snapLen > 0) {
        _classicSnapLen = snapLen > maxAutomaticPacketSize
            ? maxAutomaticPacketSize
            : snapLen;
      }
      _linkType =
          bd.getUint32(20, _endian) & PcapBinaryReader.classicLinkTypeMask;
      _readPos += 24;
      _classicHeaderParsed = true;
    }

    final isNano = _format == PcapFormat.classicNanosecond;
    final capLimit = maxPacketSize;

    while (_available >= 16) {
      final bd = ByteData.sublistView(_buffer, _readPos, _readPos + 16);
      final tsSec = bd.getUint32(0, _endian);
      final tsFraction = bd.getUint32(4, _endian);
      final inclLen = bd.getUint32(8, _endian);
      final origLen = bd.getUint32(12, _endian);

      if (inclLen > capLimit) {
        _reportDesync(
          'Classic PCAP packet length $inclLen exceeds maxPacketSize ($capLimit)',
        );
        break;
      }

      if (_available < 16 + inclLen) {
        break;
      }

      final frameStart = _readPos + 16;
      final frameOffset = _baseOffset + frameStart;
      final packetData = Uint8List(inclLen);
      if (inclLen > 0) {
        packetData.setRange(0, inclLen, _buffer, frameStart);
      }
      _readPos += 16 + inclLen;

      var tsMicro = isNano
          ? (tsSec * 1000000) + (tsFraction ~/ 1000)
          : (tsSec * 1000000) + tsFraction;
      if (fallbackTimestampToNow && tsMicro <= 0) {
        tsMicro = DateTime.now().microsecondsSinceEpoch;
      }

      results.add(
        RawCapturedPacket(
          packetNo: _packetNo++,
          timestampUs: tsMicro,
          capturedLength: inclLen,
          originalLength: origLen,
          linkType: _linkType,
          fileByteOffset: frameOffset,
          data: packetData,
        ),
      );
    }
  }

  void _drainPcapNg(List<RawCapturedPacket> results) {
    while (_available >= 8) {
      var bd = ByteData.sublistView(_buffer, _readPos, _readPos + 8);
      var blockType = bd.getUint32(0, _endian);
      var blockTotalLength = bd.getUint32(4, _endian);

      if (blockType == PcapBinaryReader.pcapNgShb) {
        if (_available < 12) break;
        final bom = ByteData.sublistView(
          _buffer,
          _readPos + 8,
          _readPos + 12,
        ).getUint32(0, Endian.big);
        _endian = bom == PcapBinaryReader.pcapNgByteOrder
            ? Endian.big
            : Endian.little;
        bd = ByteData.sublistView(_buffer, _readPos, _readPos + 8);
        blockType = bd.getUint32(0, _endian);
        blockTotalLength = bd.getUint32(4, _endian);
      }

      final maxBlockLength = maxPacketSize + 65536;
      if (blockTotalLength < 12 || blockTotalLength > maxBlockLength) {
        _reportDesync(
          'Invalid PCAPNG block length $blockTotalLength (allowed 12..$maxBlockLength)',
        );
        break;
      }

      final paddedBlockLen = (blockTotalLength + 3) & ~3;
      if (_available < paddedBlockLen) {
        break;
      }

      final blockStart = _readPos;
      final blockBd = ByteData.sublistView(
        _buffer,
        blockStart,
        blockStart + blockTotalLength,
      );
      final blockFileOffset = _baseOffset + blockStart;

      if (blockType == PcapBinaryReader.pcapNgShb) {
        _ngInterfaces.clear();
        _ngMaxSnapLen = 0;
      } else if (blockType == PcapBinaryReader.pcapNgIdb) {
        final iface = PcapBinaryReader._parseIdbBlock(
          blockBd,
          blockTotalLength,
          _endian,
        );
        if (iface != null) {
          _ngInterfaces.add(iface);
          if (iface.snapLen > 0) {
            final boundedSnap = iface.snapLen > maxAutomaticPacketSize
                ? maxAutomaticPacketSize
                : iface.snapLen;
            if (boundedSnap > _ngMaxSnapLen) {
              _ngMaxSnapLen = boundedSnap;
            }
          }
        }
      } else if (blockType == PcapBinaryReader.pcapNgEpb) {
        final packet = PcapBinaryReader._parseEpbBlock(
          sourceBytes: _buffer,
          blockBd: blockBd,
          blockOffset: blockStart,
          blockTotalLength: blockTotalLength,
          endian: _endian,
          interfaces: _ngInterfaces,
          packetNo: _packetNo,
          fileOffsetBase: blockFileOffset - blockStart,
          copyPacketData: true,
        );
        if (packet != null) {
          _packetNo++;
          results.add(
            fallbackTimestampToNow && packet.timestampUs <= 0
                ? RawCapturedPacket(
                    packetNo: packet.packetNo,
                    timestampUs: DateTime.now().microsecondsSinceEpoch,
                    capturedLength: packet.capturedLength,
                    originalLength: packet.originalLength,
                    linkType: packet.linkType,
                    fileByteOffset: packet.fileByteOffset,
                    data: packet.data,
                  )
                : packet,
          );
        }
      } else if (blockType == PcapBinaryReader.pcapNgSpb) {
        final packet = PcapBinaryReader._parseSpbBlock(
          sourceBytes: _buffer,
          blockBd: blockBd,
          blockOffset: blockStart,
          blockTotalLength: blockTotalLength,
          endian: _endian,
          interfaces: _ngInterfaces,
          packetNo: _packetNo,
          fileOffsetBase: blockFileOffset - blockStart,
          copyPacketData: true,
        );
        if (packet != null) {
          _packetNo++;
          results.add(
            fallbackTimestampToNow && packet.timestampUs <= 0
                ? RawCapturedPacket(
                    packetNo: packet.packetNo,
                    timestampUs: DateTime.now().microsecondsSinceEpoch,
                    capturedLength: packet.capturedLength,
                    originalLength: packet.originalLength,
                    linkType: packet.linkType,
                    fileByteOffset: packet.fileByteOffset,
                    data: packet.data,
                  )
                : packet,
          );
        }
      }

      _readPos += paddedBlockLen;
    }
  }

  void _reportDesync(String reason) {
    final offset = _baseOffset + _readPos;
    _isDesynced = true;
    _desyncCount++;
    _lastDesyncReason = reason;
    _clearBuffer();
    onDesync?.call(reason, offset);
  }

  void _clearBuffer() {
    _baseOffset += _writePos;
    _readPos = 0;
    _writePos = 0;
    if (_buffer.length > _shrinkThreshold) {
      _buffer = Uint8List(0);
    }
  }

  void _compactBufferIfNeeded() {
    if (_readPos == 0) return;
    if (_readPos >= _writePos) {
      _clearBuffer();
    } else if (_readPos >= 4096 && _readPos >= (_buffer.length ~/ 2)) {
      final remaining = _available;
      _buffer.setRange(0, remaining, _buffer, _readPos);
      _baseOffset += _readPos;
      _readPos = 0;
      _writePos = remaining;
    }
  }

  /// Clears buffered state and resets parser counters and desync flags for a fresh stream.
  void reset() {
    _buffer = Uint8List(0);
    _readPos = 0;
    _writePos = 0;
    _baseOffset = 0;
    _format = PcapFormat.unknown;
    _classicHeaderParsed = false;
    _endian = Endian.little;
    _linkType = 1;
    _classicSnapLen = null;
    _ngMaxSnapLen = 0;
    _packetNo = 1;
    _ngInterfaces.clear();
    _isDesynced = false;
    _desyncCount = 0;
    _lastDesyncReason = null;
  }
}
