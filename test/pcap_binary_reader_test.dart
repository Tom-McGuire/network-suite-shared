import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:network_suite_shared/network_suite_shared.dart';
import 'package:path/path.dart' as p;

void main() {
  group('PcapBinaryReader Format & Classic PCAP', () {
    test('detectFormat identifies all classic magics, PCAPNG, and unknown', () {
      Uint8List magicBytes(int magic) {
        final buf = Uint8List(4);
        ByteData.sublistView(buf).setUint32(0, magic, Endian.big);
        return buf;
      }

      expect(PcapBinaryReader.detectFormat(Uint8List(2)), PcapFormat.unknown);
      expect(
        PcapBinaryReader.detectFormat(magicBytes(PcapBinaryReader.pcapMagicBe)),
        PcapFormat.classicMicrosecond,
      );
      expect(
        PcapBinaryReader.detectFormat(magicBytes(PcapBinaryReader.pcapMagicLe)),
        PcapFormat.classicMicrosecond,
      );
      expect(
        PcapBinaryReader.detectFormat(
          magicBytes(PcapBinaryReader.pcapNanoMagicBe),
        ),
        PcapFormat.classicNanosecond,
      );
      expect(
        PcapBinaryReader.detectFormat(
          magicBytes(PcapBinaryReader.pcapNanoMagicLe),
        ),
        PcapFormat.classicNanosecond,
      );
      expect(
        PcapBinaryReader.detectFormat(magicBytes(PcapBinaryReader.pcapNgShb)),
        PcapFormat.pcapNg,
      );
      expect(
        PcapBinaryReader.detectFormat(magicBytes(0xDEADBEEF)),
        PcapFormat.unknown,
      );
    });

    test('parses classic big-endian microsecond PCAP with zero-copy offset', () {
      final frame1 = Uint8List.fromList([0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 1, 2, 3, 4]);
      final frame2 = Uint8List.fromList([0xAA, 0xAA, 0xAA, 0xAA, 0xAA, 0xAA, 5, 6]);
      final bytes = _buildClassicPcap(
        endian: Endian.big,
        nano: false,
        linkType: 1,
        packets: [
          (tsSec: 1700000000, tsFrac: 500000, frame: frame1, origLen: 64),
          (tsSec: 1700000001, tsFrac: 250, frame: frame2, origLen: 8),
        ],
      );

      final packets = PcapBinaryReader.parseBytes(bytes);
      expect(packets.length, 2);

      expect(packets[0].packetNo, 1);
      expect(packets[0].timestampUs, 1700000000500000);
      expect(packets[0].capturedLength, 10);
      expect(packets[0].originalLength, 64);
      expect(packets[0].linkType, 1);
      expect(packets[0].fileByteOffset, 40);
      expect(packets[0].data, equals(frame1));
      expect(
        bytes.sublist(packets[0].fileByteOffset, packets[0].fileByteOffset + 10),
        equals(packets[0].data),
      );
      expect(packets[0].timestampUtc.isUtc, isTrue);
      expect(packets[0].timestamp.microsecondsSinceEpoch, packets[0].timestampUs);

      expect(packets[1].packetNo, 2);
      expect(packets[1].timestampUs, 1700000001000250);
      expect(packets[1].fileByteOffset, 40 + 10 + 16);
      expect(packets[1].data, equals(frame2));
    });

    test('parses classic little-endian nanosecond PCAP and handles truncation', () {
      final frame = Uint8List.fromList([0x01, 0x02, 0x03, 0x04]);
      final bytes = _buildClassicPcap(
        endian: Endian.little,
        nano: true,
        linkType: 113,
        packets: [
          (tsSec: 10, tsFrac: 987654321, frame: frame, origLen: 4),
        ],
      );

      // Append truncated partial trailing packet header+body
      final withTrailingTruncation = Uint8List.fromList([
        ...bytes,
        0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x64, 0x00, 0x00, 0x00, 0x64, 0x00, 0x00, 0x00,
        0xAA, 0xBB,
      ]);

      final packets = PcapBinaryReader.parseBytes(withTrailingTruncation);
      expect(packets.length, 1);
      expect(packets.first.linkType, 113);
      expect(packets.first.timestampUs, 10987654); // 10s + 987654us
    });

    test('parseBytes throws FormatException on invalid/short headers and tryParseBytes returns empty', () {
      final shortHeader = Uint8List.fromList([0xD4, 0xC3, 0xB2, 0xA1, 0x02, 0x00]);
      expect(
        () => PcapBinaryReader.parseBytes(shortHeader),
        throwsFormatException,
      );
      expect(
        () => PcapBinaryReader.parseBytes(Uint8List.fromList([1, 2, 3, 4])),
        throwsFormatException,
      );
      expect(PcapBinaryReader.tryParseBytes(shortHeader), isEmpty);
      expect(PcapBinaryReader.tryParseBytes(Uint8List(4)), isEmpty);
    });

    test('parseFile and parseFileAsync read PCAP files from disk', () async {
      final dir = Directory.systemTemp.createTempSync('pcap_reader_test_');
      try {
        final file = File(p.join(dir.path, 'sample.pcap'));
        final frame = Uint8List.fromList([0xDE, 0xAD, 0xBE, 0xEF]);
        file.writeAsBytesSync(
          _buildClassicPcap(
            endian: Endian.little,
            nano: false,
            linkType: 1,
            packets: [(tsSec: 5, tsFrac: 100, frame: frame, origLen: 4)],
          ),
        );

        final syncPackets = PcapBinaryReader.parseFile(file);
        final asyncPackets = await PcapBinaryReader.parseFileAsync(file);

        expect(syncPackets, equals(asyncPackets));
        expect(syncPackets.length, 1);
        expect(syncPackets.first.data, equals(frame));
      } finally {
        dir.deleteSync(recursive: true);
      }
    });
  });

  group('PcapBinaryReader PCAPNG', () {
    test('tracks multi-IDB descriptors, multi-SHB resets, endian switching, SPB, and overflow-safe BigInt timestamps', () {
      final dummyFrame = Uint8List.fromList(List<int>.filled(16, 0xAB));

      final ngBytes = _buildPcapNg([
        // Section 1: Little-Endian
        _buildShb(endian: Endian.little),
        _buildIdb(linkType: 1, endian: Endian.little),
        _buildIdb(linkType: 113, tsResolByte: 9, endian: Endian.little),
        _buildIdb(linkType: 101, endian: Endian.little),
        _buildIdb(linkType: 1, tsResolByte: 0x80 | 32, endian: Endian.little),
        _buildIdb(linkType: 1, tsResolByte: 0x80 | 63, endian: Endian.little), // invalid -> fallback 10^6
        _buildEpb(ifId: 0, tsHigh: 0, tsLow: 2500000, frame: dummyFrame, endian: Endian.little),
        _buildEpb(ifId: 1, tsHigh: 0, tsLow: 500000000, frame: dummyFrame, endian: Endian.little),
        _buildEpb(ifId: 2, tsHigh: 0, tsLow: 123456, frame: dummyFrame, endian: Endian.little),
        _buildEpb(ifId: 3, tsHigh: 0x80000000, tsLow: 0x80000000, frame: dummyFrame, endian: Endian.little),
        _buildEpb(ifId: 4, tsHigh: 0, tsLow: 777, frame: dummyFrame, endian: Endian.little),
        _buildEpb(ifId: 99, tsHigh: 0, tsLow: 888, frame: dummyFrame, endian: Endian.little),
        _buildSpb(origLen: dummyFrame.length, frame: dummyFrame, endian: Endian.little),
        // Section 2: Big-Endian reset
        _buildShb(endian: Endian.big),
        _buildIdb(linkType: 0, endian: Endian.big),
        _buildEpb(ifId: 0, tsHigh: 0, tsLow: 42, frame: dummyFrame, endian: Endian.big),
      ]);

      final packets = PcapBinaryReader.parseBytes(ngBytes);
      expect(packets.length, 8);

      expect(packets[0].linkType, 1);
      expect(packets[0].timestampUs, 2500000);

      expect(packets[1].linkType, 113);
      expect(packets[1].timestampUs, 500000);

      expect(packets[2].linkType, 101);
      expect(packets[2].timestampUs, 123456);

      expect(packets[3].linkType, 1);
      expect(packets[3].timestampUs, 2147483648500000);

      expect(packets[4].linkType, 1);
      expect(packets[4].timestampUs, 777);

      expect(packets[5].linkType, 1); // out-of-range ifId fallback
      expect(packets[5].timestampUs, 888);

      expect(packets[6].linkType, 1); // SPB uses interface 0
      expect(packets[6].timestampUs, 0);
      expect(packets[6].data, equals(dummyFrame));

      expect(packets[7].linkType, 0); // Section 2 big-endian IDB 0
      expect(packets[7].timestampUs, 42);
    });

    test('PCAPNG SPB clamps unaligned frame without leaking padding and respects snapLen', () {
      final frame55 = Uint8List.fromList(List<int>.generate(55, (i) => i & 0xFF));

      final ng = _buildPcapNg([
        _buildShb(),
        _buildIdb(linkType: 1, snapLen: 41),
        _buildSpb(origLen: 55, frame: Uint8List.sublistView(frame55, 0, 41)),
      ]);

      final packets = PcapBinaryReader.parseBytes(ng);
      expect(packets.length, 1);
      expect(packets.first.originalLength, 55);
      expect(packets.first.capturedLength, 41);
      expect(packets.first.data, equals(frame55.sublist(0, 41)));

      // Empty interfaces fallback + corrupted trailing block
      final ngFallback = _buildPcapNg([
        _buildShb(),
        _buildSpb(origLen: 55, frame: frame55),
      ]);
      final corrupted = Uint8List.fromList([
        ...ngFallback,
        0x06, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, // length < 12
      ]);
      final fallbackPackets = PcapBinaryReader.parseBytes(corrupted);
      expect(fallbackPackets.length, 1);
      expect(fallbackPackets.first.data, equals(frame55));
    });
  });

  group('StreamingPcapParser & PcapBinaryReader.parseStream', () {
    test('incrementally parses classic PCAP fed 1 byte at a time and via Stream', () async {
      final frame1 = Uint8List.fromList([0x11, 0x22, 0x33, 0x44, 0x55]);
      final frame2 = Uint8List.fromList([0xAA, 0xBB, 0xCC]);
      final classicBytes = _buildClassicPcap(
        endian: Endian.big,
        nano: true,
        linkType: 1,
        packets: [
          (tsSec: 0, tsFrac: 0, frame: frame1, origLen: 5),
          (tsSec: 2, tsFrac: 5000000, frame: frame2, origLen: 3),
        ],
      );

      final parser = StreamingPcapParser(fallbackTimestampToNow: true);
      expect(parser.detectedFormat, PcapFormat.unknown);
      expect(parser.packetsParsed, 0);

      final collected = <RawCapturedPacket>[];
      for (var i = 0; i < classicBytes.length; i++) {
        collected.addAll(parser.appendChunk([classicBytes[i]]));
      }

      expect(parser.detectedFormat, PcapFormat.classicNanosecond);
      expect(parser.packetsParsed, 2);
      expect(collected.length, 2);
      expect(collected[0].data, equals(frame1));
      expect(collected[0].timestampUs, greaterThan(0)); // fallbackTimestampToNow
      expect(collected[0].fileByteOffset, 40);
      expect(collected[1].data, equals(frame2));
      expect(collected[1].timestampUs, 2005000);

      // parseStream wrapper test
      final streamPackets = await PcapBinaryReader.parseStream(
        Stream.fromIterable([
          classicBytes.sublist(0, 15),
          classicBytes.sublist(15, 45),
          classicBytes.sublist(45),
        ]),
      ).toList();
      expect(streamPackets.length, 2);
      expect(streamPackets[0].data, equals(frame1));
      expect(streamPackets[1].data, equals(frame2));

      // Reset clears state
      parser.reset();
      expect(parser.detectedFormat, PcapFormat.unknown);
      expect(parser.packetsParsed, 0);
    });

    test('incrementally parses PCAPNG streams across arbitrary chunk boundaries', () async {
      final frame = Uint8List.fromList([0x01, 0x80, 0xC2, 0x00, 0x00, 0x0E, 0xAA, 0xBB]);
      final ngBytes = _buildPcapNg([
        _buildShb(endian: Endian.little),
        _buildIdb(linkType: 1, snapLen: 65535, endian: Endian.little),
        _buildEpb(ifId: 0, tsHigh: 0, tsLow: 0, frame: frame, endian: Endian.little),
        _buildSpb(origLen: frame.length, frame: frame, endian: Endian.little),
      ]);

      final streamPackets = await PcapBinaryReader.parseStream(
        Stream.fromIterable([
          ngBytes.sublist(0, 7),
          ngBytes.sublist(7, 35),
          ngBytes.sublist(35, 70),
          ngBytes.sublist(70),
        ]),
        fallbackTimestampToNow: true,
      ).toList();

      expect(streamPackets.length, 2);
      expect(streamPackets[0].timestampUs, greaterThan(0));
      expect(streamPackets[0].data, equals(frame));
      expect(streamPackets[1].data, equals(frame));
      expect(streamPackets[1].timestampUs, greaterThan(0));
    });

    test('StreamingPcapParser compacts buffer cleanly over 4KB with trailing partial packet', () {
      final largeFrame = Uint8List.fromList(List<int>.filled(4500, 0x5A));
      final smallFrame = Uint8List.fromList([0x01, 0x02, 0x03, 0x04]);
      final bytes = _buildClassicPcap(
        endian: Endian.little,
        nano: false,
        linkType: 1,
        packets: [
          (tsSec: 1, tsFrac: 0, frame: largeFrame, origLen: 4500),
          (tsSec: 2, tsFrac: 0, frame: smallFrame, origLen: 4),
        ],
      );

      final parser = StreamingPcapParser();
      // Cut inside the second packet so _readPos (> 4500) < _buffer.length triggers compaction
      final splitPoint = bytes.length - 2;
      final batch1 = parser.appendChunk(bytes.sublist(0, splitPoint));
      expect(batch1.length, 1);
      expect(batch1.first.data, equals(largeFrame));

      final batch2 = parser.appendChunk(bytes.sublist(splitPoint));
      expect(batch2.length, 1);
      expect(batch2.first.data, equals(smallFrame));
      expect(batch2.first.fileByteOffset, 24 + 16 + 4500 + 16);
    });

    test('StreamingPcapParser reports desync on invalid headers and oversized packets and recovers via reset', () {
      final desyncs = <({String reason, int offset})>[];
      final parser = StreamingPcapParser(
        maxPacketSize: 128,
        onDesync: (reason, offset) => desyncs.add((reason: reason, offset: offset)),
      );
      expect(parser.appendChunk([]), isEmpty);
      expect(parser.isDesynced, isFalse);

      // Invalid magic triggers desync
      expect(parser.appendChunk([0x00, 0x01, 0x02, 0x03]), isEmpty);
      expect(parser.detectedFormat, PcapFormat.unknown);
      expect(parser.isDesynced, isTrue);
      expect(parser.desyncCount, 1);
      expect(parser.lastDesyncReason, contains('magic'));
      expect(desyncs.length, 1);

      // While desynced, trailing bytes are discarded until reset()
      parser.reset();
      expect(parser.isDesynced, isFalse);
      expect(parser.desyncCount, 0);

      // Valid classic header followed by invalid inclLen > maxPacketSize
      final badPacket = Uint8List(24 + 16);
      final bd = ByteData.sublistView(badPacket);
      bd.setUint32(0, PcapBinaryReader.pcapMagicLe, Endian.big);
      bd.setUint32(20, 1, Endian.little);
      bd.setUint32(24 + 8, 999999, Endian.little); // exceeds 128

      expect(parser.appendChunk(badPacket), isEmpty);
      expect(parser.isDesynced, isTrue);
      expect(parser.lastDesyncReason, contains('999999'));
      expect(desyncs.last.offset, 24);

      // After reset, valid packets parse cleanly again
      parser.reset();
      final validFrame = Uint8List.fromList([0xAA, 0xBB, 0xCC, 0xDD]);
      final validStream = _buildClassicPcap(
        endian: Endian.little,
        nano: false,
        linkType: 1,
        packets: [(tsSec: 10, tsFrac: 5, frame: validFrame, origLen: 4)],
      );
      final recovered = parser.appendChunk(validStream);
      expect(parser.isDesynced, isFalse);
      expect(recovered.length, 1);
      expect(recovered.first.data, equals(validFrame));

      // Invalid PCAPNG block length triggers desync
      final ngParser = StreamingPcapParser(maxPacketSize: 64);
      final badNg = Uint8List(16);
      final ngBd = ByteData.sublistView(badNg);
      ngBd.setUint32(0, PcapBinaryReader.pcapNgShb, Endian.big);
      ngBd.setUint32(4, 4, Endian.little); // invalid < 12
      ngBd.setUint32(8, PcapBinaryReader.pcapNgByteOrder, Endian.big);
      expect(ngParser.appendChunk(badNg), isEmpty);
      expect(ngParser.isDesynced, isTrue);
      expect(ngParser.desyncCount, 1);
    });

    test('StreamingPcapParser allows inclLen == 0, derives cap from snaplen, and masks classic FCS linkType bits', () {
      final zeroFrame = Uint8List(0);
      final jumboFrame = Uint8List.fromList(List<int>.filled(300000, 0x42));

      // Link type with upper 4 FCS flag bits set (0xF0000001 -> 1) and large snaplen
      final bytes = _buildClassicPcap(
        endian: Endian.little,
        nano: false,
        linkType: 0xF0000001,
        snapLen: 524288,
        packets: [
          (tsSec: 1, tsFrac: 10, frame: zeroFrame, origLen: 0),
          (tsSec: 2, tsFrac: 20, frame: jumboFrame, origLen: 300000),
        ],
      );

      // parseBytes masks linkType
      final batch = PcapBinaryReader.parseBytes(bytes);
      expect(batch.length, 2);
      expect(batch[0].linkType, 1);
      expect(batch[0].capturedLength, 0);
      expect(batch[0].data, isEmpty);
      expect(batch[1].linkType, 1);
      expect(batch[1].capturedLength, 300000);

      // StreamingPcapParser uses snaplen (524288) automatically and accepts inclLen == 0 & 300KB TSO/GRO frame
      final parser = StreamingPcapParser();
      final streamed = parser.appendChunk(bytes);
      expect(parser.isDesynced, isFalse);
      expect(parser.maxPacketSize, 524288);
      expect(streamed.length, 2);
      expect(streamed[0].capturedLength, 0);
      expect(streamed[0].linkType, 1);
      expect(streamed[1].capturedLength, 300000);
      expect(streamed[1].data, equals(jumboFrame));
    });

    test('PcapBinaryReader.readFile streams classic PCAP and PCAPNG files in small chunks', () async {
      final dir = Directory.systemTemp.createTempSync('pcap_stream_file_');
      try {
        final f1 = Uint8List.fromList([0x01, 0x02, 0x03, 0x04, 0x05]);
        final f2 = Uint8List.fromList([0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]);

        final classicFile = File(p.join(dir.path, 'classic.pcap'));
        classicFile.writeAsBytesSync(
          _buildClassicPcap(
            endian: Endian.little,
            nano: false,
            linkType: 0x30000001,
            packets: [
              (tsSec: 100, tsFrac: 1, frame: f1, origLen: 5),
              (tsSec: 101, tsFrac: 2, frame: f2, origLen: 6),
            ],
          ),
        );

        final classicRead = await PcapBinaryReader.readFile(
          classicFile,
          chunkSize: 13,
        ).toList();
        final classicParsed = PcapBinaryReader.parseFile(classicFile);
        expect(classicRead, equals(classicParsed));

        final ngFile = File(p.join(dir.path, 'capture.pcapng'));
        ngFile.writeAsBytesSync(
          _buildPcapNg([
            _buildShb(endian: Endian.little),
            _buildIdb(linkType: 1, snapLen: 65535, endian: Endian.little),
            _buildEpb(ifId: 0, tsHigh: 0, tsLow: 12345, frame: f1),
            _buildEpb(ifId: 0, tsHigh: 0, tsLow: 67890, frame: f2),
          ]),
        );

        final ngRead = await PcapBinaryReader.readFile(
          ngFile,
          chunkSize: 19,
        ).toList();
        final ngParsed = PcapBinaryReader.parseFile(ngFile);
        expect(ngRead, equals(ngParsed));
      } finally {
        dir.deleteSync(recursive: true);
      }
    });

    test('RawCapturedPacket equality and hashCode compare value and data', () {
      final a = RawCapturedPacket(
        packetNo: 1,
        timestampUs: 100,
        capturedLength: 3,
        originalLength: 3,
        linkType: 1,
        fileByteOffset: 40,
        data: Uint8List.fromList([1, 2, 3]),
      );
      final b = RawCapturedPacket(
        packetNo: 1,
        timestampUs: 100,
        capturedLength: 3,
        originalLength: 3,
        linkType: 1,
        fileByteOffset: 40,
        data: Uint8List.fromList([1, 2, 3]),
      );
      final c = RawCapturedPacket(
        packetNo: 1,
        timestampUs: 100,
        capturedLength: 3,
        originalLength: 3,
        linkType: 1,
        fileByteOffset: 40,
        data: Uint8List.fromList([1, 2, 4]),
      );

      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
      expect(a, isNot(equals(c)));
      expect(a.toString(), contains('#1'));
    });
  });
}

Uint8List _buildClassicPcap({
  required Endian endian,
  required bool nano,
  required int linkType,
  int snapLen = 65535,
  required List<({int tsSec, int tsFrac, Uint8List frame, int origLen})> packets,
}) {
  final out = BytesBuilder();
  final hdr = Uint8List(24);
  final gBd = ByteData.sublistView(hdr);
  final magic = nano
      ? (endian == Endian.big
            ? PcapBinaryReader.pcapNanoMagicBe
            : PcapBinaryReader.pcapNanoMagicLe)
      : (endian == Endian.big
            ? PcapBinaryReader.pcapMagicBe
            : PcapBinaryReader.pcapMagicLe);
  gBd.setUint32(0, magic, Endian.big);
  gBd.setUint16(4, 2, endian);
  gBd.setUint16(6, 4, endian);
  gBd.setUint32(16, snapLen, endian);
  gBd.setUint32(20, linkType, endian);
  out.add(hdr);

  for (final pkt in packets) {
    final pHdr = Uint8List(16);
    final pBd = ByteData.sublistView(pHdr);
    pBd.setUint32(0, pkt.tsSec, endian);
    pBd.setUint32(4, pkt.tsFrac, endian);
    pBd.setUint32(8, pkt.frame.length, endian);
    pBd.setUint32(12, pkt.origLen, endian);
    out.add(pHdr);
    out.add(pkt.frame);
  }
  return out.toBytes();
}

Uint8List _buildPcapNg(List<Uint8List> blocks) {
  final out = BytesBuilder();
  for (final b in blocks) {
    out.add(b);
  }
  return out.toBytes();
}

Uint8List _buildShb({Endian endian = Endian.little}) {
  const len = 28;
  final buf = Uint8List(len);
  final bd = ByteData.sublistView(buf);
  bd.setUint32(0, PcapBinaryReader.pcapNgShb, endian);
  bd.setUint32(4, len, endian);
  bd.setUint32(8, PcapBinaryReader.pcapNgByteOrder, endian);
  bd.setUint16(12, 1, endian);
  bd.setUint16(14, 0, endian);
  bd.setUint32(16, 0xFFFFFFFF, endian);
  bd.setUint32(20, 0xFFFFFFFF, endian);
  bd.setUint32(24, len, endian);
  return buf;
}

Uint8List _buildIdb({
  required int linkType,
  int snapLen = 65535,
  int? tsResolByte,
  Endian endian = Endian.little,
}) {
  final hasOpt = tsResolByte != null;
  final len = hasOpt ? 28 : 20;
  final buf = Uint8List(len);
  final bd = ByteData.sublistView(buf);
  bd.setUint32(0, PcapBinaryReader.pcapNgIdb, endian);
  bd.setUint32(4, len, endian);
  bd.setUint16(8, linkType, endian);
  bd.setUint16(10, 0, endian);
  bd.setUint32(12, snapLen, endian);
  if (hasOpt) {
    bd.setUint16(16, 9, endian); // if_tsresol
    bd.setUint16(18, 1, endian);
    bd.setUint8(20, tsResolByte);
    bd.setUint16(24, 0, endian); // opt_endofopt
    bd.setUint16(26, 0, endian);
  }
  bd.setUint32(len - 4, len, endian);
  return buf;
}

Uint8List _buildEpb({
  required int ifId,
  required int tsHigh,
  required int tsLow,
  required Uint8List frame,
  Endian endian = Endian.little,
}) {
  final paddedDataLen = (frame.length + 3) & ~3;
  final len = 32 + paddedDataLen;
  final buf = Uint8List(len);
  final bd = ByteData.sublistView(buf);
  bd.setUint32(0, PcapBinaryReader.pcapNgEpb, endian);
  bd.setUint32(4, len, endian);
  bd.setUint32(8, ifId, endian);
  bd.setUint32(12, tsHigh, endian);
  bd.setUint32(16, tsLow, endian);
  bd.setUint32(20, frame.length, endian);
  bd.setUint32(24, frame.length, endian);
  buf.setRange(28, 28 + frame.length, frame);
  bd.setUint32(len - 4, len, endian);
  return buf;
}

Uint8List _buildSpb({
  required int origLen,
  required Uint8List frame,
  Endian endian = Endian.little,
}) {
  final paddedDataLen = (frame.length + 3) & ~3;
  final len = 16 + paddedDataLen;
  final buf = Uint8List(len);
  final bd = ByteData.sublistView(buf);
  bd.setUint32(0, PcapBinaryReader.pcapNgSpb, endian);
  bd.setUint32(4, len, endian);
  bd.setUint32(8, origLen, endian);
  buf.setRange(12, 12 + frame.length, frame);
  bd.setUint32(len - 4, len, endian);
  return buf;
}
