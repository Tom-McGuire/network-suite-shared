/// Represents a single successfully parsed target segment from a multi-range
/// target expression (e.g. a CIDR block, hyphenated IP range, or single IPv4).
class ParsedTargetSegment {
  /// Original trimmed token as supplied by the caller (e.g. `"10.101.100/23"`).
  final String rawToken;

  /// Canonical normalized form of this segment (e.g. `"10.101.100.0/23"`).
  final String normalized;

  /// Uncapped number of usable host IPv4 addresses represented by this segment.
  final int hostCount;

  const ParsedTargetSegment({
    required this.rawToken,
    required this.normalized,
    required this.hostCount,
  });

  @override
  String toString() =>
      'ParsedTargetSegment(rawToken: $rawToken, normalized: $normalized, hostCount: $hostCount)';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ParsedTargetSegment &&
          runtimeType == other.runtimeType &&
          rawToken == other.rawToken &&
          normalized == other.normalized &&
          hostCount == other.hostCount;

  @override
  int get hashCode => Object.hash(rawToken, normalized, hostCount);
}

/// Result of parsing and expanding a single- or multi-range IPv4 target string.
class TargetExpansionResult {
  /// Deduplicated list of expanded IPv4 host strings, capped at `maxHosts`.
  final List<String> hosts;

  /// Successfully parsed target segments in input order.
  final List<ParsedTargetSegment> segments;

  /// Unrecognized or invalid tokens encountered during parsing.
  final List<String> invalidTokens;

  /// Whether [totalUncappedCount] exceeded the configured `maxHosts` cap.
  final bool wasTruncated;

  /// Exact deduplicated count of unique host IPv4 addresses across all valid
  /// [segments] prior to applying the `maxHosts` cap.
  final int totalUncappedCount;

  /// Returns `true` when at least one host was expanded and no tokens were invalid.
  bool get isValid => hosts.isNotEmpty && invalidTokens.isEmpty;

  /// Returns `true` when more than one valid target segment was parsed.
  bool get isMultiRange => segments.length > 1;

  /// Canonical comma-separated representation of all valid [segments].
  String get canonicalInput => segments.map((s) => s.normalized).join(', ');

  const TargetExpansionResult({
    required this.hosts,
    required this.segments,
    required this.invalidTokens,
    required this.wasTruncated,
    required this.totalUncappedCount,
  });

  @override
  String toString() =>
      'TargetExpansionResult(hosts: ${hosts.length}, segments: ${segments.length}, '
      'invalidTokens: ${invalidTokens.length}, wasTruncated: $wasTruncated, '
      'totalUncappedCount: $totalUncappedCount)';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TargetExpansionResult &&
          runtimeType == other.runtimeType &&
          wasTruncated == other.wasTruncated &&
          totalUncappedCount == other.totalUncappedCount &&
          _listEquals(hosts, other.hosts) &&
          _listEquals(segments, other.segments) &&
          _listEquals(invalidTokens, other.invalidTokens);

  @override
  int get hashCode => Object.hash(
    Object.hashAll(hosts),
    Object.hashAll(segments),
    Object.hashAll(invalidTokens),
    wasTruncated,
    totalUncappedCount,
  );

  static bool _listEquals<T>(List<T> a, List<T> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

typedef _IpInterval = ({int start, int end});

/// Shared multi-range IPv4 target parser, deduplicator, and host-cap enforcer
/// used across Network Suite scanners (e.g. ARP Scout, Net Route Scout).
///
/// Supports splitting tokens on `,`, `&`, `;`, and newlines, and parses:
/// - Standard CIDR (`10.101.1.0/25`, `/8`..`/32`)
/// - Shorthand 3-octet CIDR (`10.101.100/23` -> `10.101.100.0/23`)
/// - Short hyphenated ranges (`10.101.1.1-50`)
/// - Full hyphenated ranges (`10.101.1.1-10.101.1.120`, cross-octet supported)
/// - Single IPv4 addresses (`10.101.0.1`)
class TargetRangeParser {
  /// Default combined unique host cap across all segments.
  static const int defaultMaxHosts = 2048;

  /// Hard upper bound for [parse]'s `maxHosts` parameter to prevent accidental
  /// memory exhaustion on very wide ranges (e.g. `/8` or `/16`).
  static const int maxAllowedHosts = 4096;

  static const int _minCidrPrefix = 8;
  static const int _maxCidrPrefix = 32;

  static final RegExp _tokenDelimiter = RegExp(r'[,;&\r\n]+');
  static final RegExp _octetRegex = RegExp(r'^\d{1,3}$');

  /// Parses [input] into expanded, deduplicated IPv4 host targets without
  /// throwing on malformed tokens.
  ///
  /// [maxHosts] defaults to [defaultMaxHosts] (`2048`) and is clamped to
  /// `0..maxAllowedHosts` (`4096`).
  static TargetExpansionResult parse(
    String input, {
    int maxHosts = defaultMaxHosts,
  }) {
    final effectiveMaxHosts = maxHosts < 0
        ? 0
        : (maxHosts > maxAllowedHosts ? maxAllowedHosts : maxHosts);

    final rawTokens = input
        .split(_tokenDelimiter)
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty);

    final segments = <ParsedTargetSegment>[];
    final invalidTokens = <String>[];
    final intervals = <_IpInterval>[];
    final uniqueHostInts = <int>{}; // LinkedHashSet preserving insertion order

    for (final token in rawTokens) {
      final parsed = _parseSingleToken(token);
      if (parsed == null) {
        invalidTokens.add(token);
        continue;
      }

      segments.add(parsed.segment);
      intervals.add(parsed.interval);

      if (uniqueHostInts.length < effectiveMaxHosts) {
        for (var ip = parsed.interval.start; ip <= parsed.interval.end; ip++) {
          uniqueHostInts.add(ip);
          if (uniqueHostInts.length >= effectiveMaxHosts) {
            break;
          }
        }
      }
    }

    final totalUncappedCount = _countUniqueHostsInIntervals(intervals);
    final wasTruncated = totalUncappedCount > uniqueHostInts.length;
    final hosts = uniqueHostInts.map(_intToIpv4).toList(growable: false);

    return TargetExpansionResult(
      hosts: hosts,
      segments: List<ParsedTargetSegment>.unmodifiable(segments),
      invalidTokens: List<String>.unmodifiable(invalidTokens),
      wasTruncated: wasTruncated,
      totalUncappedCount: totalUncappedCount,
    );
  }

  static ({ParsedTargetSegment segment, _IpInterval interval})?
  _parseSingleToken(String token) {
    if (token.contains('/')) {
      return _parseCidr(token);
    }
    if (token.contains('-')) {
      return _parseHyphenRange(token);
    }
    final ipInt = _parseIpv4ToInt(token);
    if (ipInt == null) return null;

    final normalized = _intToIpv4(ipInt);
    return (
      segment: ParsedTargetSegment(
        rawToken: token,
        normalized: normalized,
        hostCount: 1,
      ),
      interval: (start: ipInt, end: ipInt),
    );
  }

  static ({ParsedTargetSegment segment, _IpInterval interval})? _parseCidr(
    String token,
  ) {
    final parts = token.split('/');
    if (parts.length != 2) return null;

    final rawIp = parts[0].trim();
    final rawPrefix = parts[1].trim();
    if (!_octetRegex.hasMatch(rawPrefix)) return null;

    final prefix = int.tryParse(rawPrefix);
    if (prefix == null ||
        prefix < _minCidrPrefix ||
        prefix > _maxCidrPrefix) {
      return null;
    }

    // Support shorthand 3-octet CIDR (e.g. "10.101.100/23" -> "10.101.100.0/23")
    int? ipInt;
    final ipOctets = rawIp.split('.');
    if (ipOctets.length == 3) {
      ipInt = _parseIpv4ToInt('$rawIp.0');
    } else if (ipOctets.length == 4) {
      ipInt = _parseIpv4ToInt(rawIp);
    }
    if (ipInt == null) return null;

    final hostBits = 32 - prefix;
    final mask = hostBits == 32 ? 0 : ((0xFFFFFFFF << hostBits) & 0xFFFFFFFF);
    final network = ipInt & mask;
    final broadcast = network | (~mask & 0xFFFFFFFF);

    final int start;
    final int end;
    if (prefix >= 31) {
      // /32 single host; /31 RFC 3021 point-to-point (both addresses usable)
      start = network;
      end = broadcast;
    } else {
      start = network + 1;
      end = broadcast - 1;
    }

    final hostCount = (end - start) + 1;
    final normalized = '${_intToIpv4(network)}/$prefix';
    return (
      segment: ParsedTargetSegment(
        rawToken: token,
        normalized: normalized,
        hostCount: hostCount,
      ),
      interval: (start: start, end: end),
    );
  }

  static ({ParsedTargetSegment segment, _IpInterval interval})?
  _parseHyphenRange(String token) {
    final parts = token.split('-');
    if (parts.length != 2) return null;

    final left = parts[0].trim();
    final right = parts[1].trim();

    final startInt = _parseIpv4ToInt(left);
    if (startInt == null) return null;

    int? endInt;
    String normalized;

    if (!right.contains('.') && _octetRegex.hasMatch(right)) {
      // Short hyphenated range: e.g. "10.101.1.1-50"
      final endOctet = int.tryParse(right);
      if (endOctet == null || endOctet < 0 || endOctet > 255) return null;
      endInt = (startInt & 0xFFFFFF00) | endOctet;
      if (endInt < startInt) return null;
      normalized = '${_intToIpv4(startInt)}-$endOctet';
    } else {
      // Full hyphenated range: e.g. "10.101.1.1-10.101.1.120" or cross-octet
      endInt = _parseIpv4ToInt(right);
      if (endInt == null || endInt < startInt) return null;
      normalized = '${_intToIpv4(startInt)}-${_intToIpv4(endInt)}';
    }

    final hostCount = (endInt - startInt) + 1;
    return (
      segment: ParsedTargetSegment(
        rawToken: token,
        normalized: normalized,
        hostCount: hostCount,
      ),
      interval: (start: startInt, end: endInt),
    );
  }

  static int _countUniqueHostsInIntervals(List<_IpInterval> intervals) {
    if (intervals.isEmpty) return 0;
    final sorted = List<_IpInterval>.of(intervals)
      ..sort((a, b) {
        final cmp = a.start.compareTo(b.start);
        return cmp != 0 ? cmp : a.end.compareTo(b.end);
      });

    var total = 0;
    var curStart = sorted.first.start;
    var curEnd = sorted.first.end;

    for (var i = 1; i < sorted.length; i++) {
      final next = sorted[i];
      if (next.start <= curEnd + 1) {
        if (next.end > curEnd) {
          curEnd = next.end;
        }
      } else {
        total += (curEnd - curStart) + 1;
        curStart = next.start;
        curEnd = next.end;
      }
    }
    total += (curEnd - curStart) + 1;
    return total;
  }

  static int? _parseIpv4ToInt(String ip) {
    final trimmed = ip.trim();
    if (trimmed.isEmpty) return null;
    final parts = trimmed.split('.');
    if (parts.length != 4) return null;

    var result = 0;
    for (final part in parts) {
      if (!_octetRegex.hasMatch(part)) return null;
      final value = int.tryParse(part);
      if (value == null || value < 0 || value > 255) return null;
      result = (result << 8) | value;
    }
    return result;
  }

  static String _intToIpv4(int value) {
    final o0 = (value >> 24) & 0xFF;
    final o1 = (value >> 16) & 0xFF;
    final o2 = (value >> 8) & 0xFF;
    final o3 = value & 0xFF;
    return '$o0.$o1.$o2.$o3';
  }
}
