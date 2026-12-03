import 'package:flutter_test/flutter_test.dart';
import 'package:network_suite_shared/network_suite_shared.dart';

void main() {
  group('TargetRangeParser Single Segments', () {
    test('parses standard CIDR blocks (/25, /24, /31, /32) and normalizes host bits', () {
      final cidr25 = TargetRangeParser.parse('10.101.1.0/25');
      expect(cidr25.isValid, isTrue);
      expect(cidr25.isMultiRange, isFalse);
      expect(cidr25.wasTruncated, isFalse);
      expect(cidr25.totalUncappedCount, 126);
      expect(cidr25.hosts.length, 126);
      expect(cidr25.hosts.first, '10.101.1.1');
      expect(cidr25.hosts.last, '10.101.1.126');
      expect(cidr25.canonicalInput, '10.101.1.0/25');

      // Non-zero host bits normalize to network address
      final hostBits = TargetRangeParser.parse('10.101.1.55/24');
      expect(hostBits.isValid, isTrue);
      expect(hostBits.hosts.length, 254);
      expect(hostBits.canonicalInput, '10.101.1.0/24');
      expect(hostBits.segments.single.rawToken, '10.101.1.55/24');
      expect(hostBits.segments.single.normalized, '10.101.1.0/24');
      expect(hostBits.segments.single.hostCount, 254);

      // /31 RFC 3021 point-to-point includes both addresses
      final cidr31 = TargetRangeParser.parse('10.101.0.4/31');
      expect(cidr31.isValid, isTrue);
      expect(cidr31.hosts, ['10.101.0.4', '10.101.0.5']);
      expect(cidr31.totalUncappedCount, 2);

      // /32 single host
      final cidr32 = TargetRangeParser.parse('10.101.0.9/32');
      expect(cidr32.isValid, isTrue);
      expect(cidr32.hosts, ['10.101.0.9']);
      expect(cidr32.totalUncappedCount, 1);
    });

    test('normalizes shorthand 3-octet CIDR (a.b.c/prefix -> a.b.c.0/prefix)', () {
      final res = TargetRangeParser.parse('10.101.100/23');
      expect(res.isValid, isTrue);
      expect(res.hosts.length, 510);
      expect(res.hosts.first, '10.101.100.1');
      expect(res.hosts.last, '10.101.101.254');
      expect(res.canonicalInput, '10.101.100.0/23');
      expect(res.segments.single.rawToken, '10.101.100/23');
      expect(res.segments.single.normalized, '10.101.100.0/23');
      expect(res.segments.single.hostCount, 510);
    });

    test('parses short hyphenated ranges within the same /24', () {
      final res = TargetRangeParser.parse('10.101.1.1-50');
      expect(res.isValid, isTrue);
      expect(res.hosts.length, 50);
      expect(res.hosts.first, '10.101.1.1');
      expect(res.hosts.last, '10.101.1.50');
      expect(res.canonicalInput, '10.101.1.1-50');

      final single = TargetRangeParser.parse('10.101.1.5-5');
      expect(single.isValid, isTrue);
      expect(single.hosts, ['10.101.1.5']);
    });

    test('parses full and cross-octet hyphenated ranges', () {
      final sameOctet = TargetRangeParser.parse('10.101.1.1-10.101.1.120');
      expect(sameOctet.isValid, isTrue);
      expect(sameOctet.hosts.length, 120);
      expect(sameOctet.hosts.first, '10.101.1.1');
      expect(sameOctet.hosts.last, '10.101.1.120');

      final crossOctet = TargetRangeParser.parse('10.101.1.240-10.101.2.20');
      expect(crossOctet.isValid, isTrue);
      expect(crossOctet.hosts.length, 37); // 240..255 (16) + 0..20 (21)
      expect(crossOctet.hosts.first, '10.101.1.240');
      expect(crossOctet.hosts[15], '10.101.1.255');
      expect(crossOctet.hosts[16], '10.101.2.0');
      expect(crossOctet.hosts.last, '10.101.2.20');
      expect(crossOctet.canonicalInput, '10.101.1.240-10.101.2.20');
    });

    test('parses single IPv4 addresses', () {
      final res = TargetRangeParser.parse('  10.101.0.1  ');
      expect(res.isValid, isTrue);
      expect(res.isMultiRange, isFalse);
      expect(res.hosts, ['10.101.0.1']);
      expect(res.canonicalInput, '10.101.0.1');
      expect(res.totalUncappedCount, 1);
    });
  });

  group('TargetRangeParser Multi-Range, Deduplication, Caps & Validation', () {
    test('splits on commas, ampersands, semicolons, and newlines (spec example = 890 hosts)', () {
      final res = TargetRangeParser.parse(
        '10.101.1.0/25 & 10.101.50.0/24 & 10.101.100/23',
      );
      expect(res.isValid, isTrue);
      expect(res.isMultiRange, isTrue);
      expect(res.wasTruncated, isFalse);
      expect(res.invalidTokens, isEmpty);
      expect(res.segments.length, 3);
      expect(res.totalUncappedCount, 890); // 126 + 254 + 510
      expect(res.hosts.length, 890);
      expect(
        res.canonicalInput,
        '10.101.1.0/25, 10.101.50.0/24, 10.101.100.0/23',
      );

      // Mixed delimiters with empty tokens & CRLF
      final mixed = TargetRangeParser.parse(
        '10.0.0.1, , 10.0.0.2; 10.0.0.3 &\n10.0.0.4\r\n; 10.0.0.5',
      );
      expect(mixed.isValid, isTrue);
      expect(mixed.isMultiRange, isTrue);
      expect(mixed.hosts, [
        '10.0.0.1',
        '10.0.0.2',
        '10.0.0.3',
        '10.0.0.4',
        '10.0.0.5',
      ]);
    });

    test('deduplicates overlapping ranges while preserving first-seen order', () {
      final res = TargetRangeParser.parse(
        '10.101.1.1-10, 10.101.1.5-15, 10.101.1.0/24',
      );
      expect(res.isValid, isTrue);
      expect(res.totalUncappedCount, 254);
      expect(res.hosts.length, 254);
      expect(res.hosts.first, '10.101.1.1');
      expect(res.hosts.last, '10.101.1.254');
      expect(res.hosts.toSet().length, 254);
    });

    test('enforces maxHosts cap, sets wasTruncated, and computes exact uncapped count on /16 and /8', () {
      // Default cap = 2048 on a /16 (65,534 hosts) + overlapping /24
      final slash16 = TargetRangeParser.parse('10.101.0.0/16, 10.101.1.0/24');
      expect(slash16.isValid, isTrue);
      expect(slash16.wasTruncated, isTrue);
      expect(slash16.hosts.length, TargetRangeParser.defaultMaxHosts);
      expect(slash16.totalUncappedCount, 65534);
      expect(slash16.hosts.first, '10.101.0.1');

      // Custom cap up to maxAllowedHosts (4096); values > 4096 are clamped
      final clamped = TargetRangeParser.parse('10.0.0.0/8', maxHosts: 10000);
      expect(clamped.wasTruncated, isTrue);
      expect(clamped.hosts.length, TargetRangeParser.maxAllowedHosts);
      expect(clamped.totalUncappedCount, 16777214);

      // Small custom cap
      final smallCap = TargetRangeParser.parse('10.101.1.0/24', maxHosts: 10);
      expect(smallCap.wasTruncated, isTrue);
      expect(smallCap.hosts.length, 10);
      expect(smallCap.totalUncappedCount, 254);
      expect(smallCap.hosts.last, '10.101.1.10');

      // Exact boundary: not truncated when total == maxHosts
      final exact = TargetRangeParser.parse('10.101.1.1-10', maxHosts: 10);
      expect(exact.wasTruncated, isFalse);
      expect(exact.hosts.length, 10);

      // maxHosts <= 0 clamps cleanly to 0
      final zeroCap = TargetRangeParser.parse('10.101.1.1-5', maxHosts: -5);
      expect(zeroCap.hosts, isEmpty);
      expect(zeroCap.wasTruncated, isTrue);
      expect(zeroCap.totalUncappedCount, 5);
    });

    test('reports invalid tokens without throwing and keeps valid sibling segments', () {
      final res = TargetRangeParser.parse(
        '10.101.1.1, not-an-ip, 10.0.0.0/7, 10.0.0.0/33, 999.1.1.1, '
        '10.1.1.50-10, 10.1.1.10-10.1.1.5, 10.1/24, 10.1.1.1-2-3, 10.101.1.2',
      );
      expect(res.isValid, isFalse);
      expect(res.hosts, ['10.101.1.1', '10.101.1.2']);
      expect(res.segments.length, 2);
      expect(res.invalidTokens, [
        'not-an-ip',
        '10.0.0.0/7',
        '10.0.0.0/33',
        '999.1.1.1',
        '10.1.1.50-10',
        '10.1.1.10-10.1.1.5',
        '10.1/24',
        '10.1.1.1-2-3',
      ]);
    });

    test('handles empty or delimiter-only input safely', () {
      final empty = TargetRangeParser.parse('   , ; & \n  ');
      expect(empty.isValid, isFalse);
      expect(empty.isMultiRange, isFalse);
      expect(empty.hosts, isEmpty);
      expect(empty.segments, isEmpty);
      expect(empty.invalidTokens, isEmpty);
      expect(empty.wasTruncated, isFalse);
      expect(empty.totalUncappedCount, 0);
      expect(empty.canonicalInput, isEmpty);
    });

    test('ParsedTargetSegment and TargetExpansionResult value equality, hashCode, and toString', () {
      const s1 = ParsedTargetSegment(
        rawToken: '10.101.100/23',
        normalized: '10.101.100.0/23',
        hostCount: 510,
      );
      const s2 = ParsedTargetSegment(
        rawToken: '10.101.100/23',
        normalized: '10.101.100.0/23',
        hostCount: 510,
      );
      expect(s1, equals(s2));
      expect(s1.hashCode, equals(s2.hashCode));
      expect(s1.toString(), contains('10.101.100.0/23'));

      final r1 = TargetRangeParser.parse('10.101.1.1-3');
      final r2 = TargetRangeParser.parse('10.101.1.1-3');
      final r3 = TargetRangeParser.parse('10.101.1.1-4');
      expect(r1, equals(r2));
      expect(r1.hashCode, equals(r2.hashCode));
      expect(r1, isNot(equals(r3)));
      expect(r1.toString(), contains('hosts: 3'));
    });
  });
}
