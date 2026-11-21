import 'dart:io';

import '../models/shared_device.dart';
import 'arp_cache_entry.dart';

/// Process execution hook for testing [ArpCacheParser] without spawning OS processes.
typedef ArpProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);

/// File read hook for testing `/proc/net/arp` parsing without touching the host filesystem.
typedef ArpFileReader = Future<String?> Function(String path);

/// File existence check hook for testing executable resolution.
typedef ArpFileExistsCheck = bool Function(String path);

/// Cross-platform parser and OS reader for local ARP / neighbor tables
/// (`arp -a` on Windows, `ip neigh` / `/proc/net/arp` / `arp -an` on Linux/macOS).
class ArpCacheParser {
  ArpCacheParser({
    ArpProcessRunner? processRunner,
    ArpFileReader? fileReader,
    ArpFileExistsCheck? fileExists,
    bool? isWindows,
    bool? isLinux,
    bool? isMacOS,
    Map<String, String>? environment,
  }) : _processRunner = processRunner ?? _defaultProcessRunner,
       _fileReader = fileReader ?? _defaultFileReader,
       _fileExists = fileExists ?? _defaultFileExists,
       _isWindows = isWindows ?? Platform.isWindows,
       _isLinux = isLinux ?? Platform.isLinux,
       _isMacOS = isMacOS ?? Platform.isMacOS,
       _environment = environment ?? Platform.environment;

  final ArpProcessRunner _processRunner;
  final ArpFileReader _fileReader;
  final ArpFileExistsCheck _fileExists;
  final bool _isWindows;
  final bool _isLinux;
  final bool _isMacOS;
  final Map<String, String> _environment;

  static Future<ProcessResult> _defaultProcessRunner(
    String executable,
    List<String> arguments,
  ) {
    return Process.run(executable, arguments);
  }

  static Future<String?> _defaultFileReader(String path) async {
    final file = File(path);
    if (!await file.exists()) return null;
    return file.readAsString();
  }

  static bool _defaultFileExists(String path) => File(path).existsSync();

  static final RegExp _winIfaceRegex = RegExp(
    r'(?:Interface:\s*(\d{1,3}(?:\.\d{1,3}){3})|(\d{1,3}(?:\.\d{1,3}){3})\s+---\s+0x[0-9a-fA-F]+)',
    caseSensitive: false,
  );

  static final RegExp _winEntryRegex = RegExp(
    r'^\s*(\d{1,3}(?:\.\d{1,3}){3})\s+([0-9a-fA-F]{2}(?:[:-][0-9a-fA-F]{2}){5})\s+(\S+)',
  );

  static final RegExp _unixArpRegex = RegExp(
    r'\((\d{1,3}(?:\.\d{1,3}){3})\)\s+at\s+([0-9a-fA-F]{1,2}(?::[0-9a-fA-F]{1,2}){5})\s+.*?on\s+(\S+)',
    caseSensitive: false,
  );

  static final RegExp _macInTextRegex = RegExp(
    r'\b(?:[0-9a-fA-F]{1,2}[:-]){5}[0-9a-fA-F]{1,2}\b|\b(?:[0-9a-fA-F]{4}\.){2}[0-9a-fA-F]{4}\b',
  );

  /// Validates that [ip] is a well-formed dotted-quad IPv4 address (`0..255` per octet).
  static bool isValidIpv4(String ip) {
    final trimmed = ip.trim();
    if (trimmed.isEmpty) return false;
    final parts = trimmed.split('.');
    if (parts.length != 4) return false;
    final digitRegex = RegExp(r'^\d{1,3}$');
    for (final part in parts) {
      if (!digitRegex.hasMatch(part)) return false;
      final value = int.tryParse(part);
      if (value == null || value < 0 || value > 255) return false;
    }
    return true;
  }

  /// Normalizes MAC addresses including single-digit hex octets emitted by
  /// macOS/BSD `arp -an` (e.g. `"0:1a:2:3c:4d:5e"` -> `"00:1A:02:3C:4D:5E"`).
  static String normalizeVariableHexMac(String raw) {
    final trimmed = raw.trim();
    if (trimmed.contains(':') || trimmed.contains('-')) {
      final parts = trimmed.split(RegExp(r'[:-]'));
      if (parts.length == 6 &&
          parts.every((part) => RegExp(r'^[0-9a-fA-F]{1,2}$').hasMatch(part))) {
        return parts.map((p) => p.padLeft(2, '0').toUpperCase()).join(':');
      }
    }
    return SharedDevice.normalizeMac(trimmed);
  }

  /// Returns `true` for broadcast, zero/incomplete, loopback, network/subnet
  /// broadcast, or multicast IPv4/MAC addresses that should be excluded from
  /// host ARP tables by default.
  static bool isIgnoredBroadcastOrMulticast(String ip, String mac) {
    if (!_isUsableMacAddress(mac)) return true;
    if (!isValidIpv4(ip)) return true;

    final octets = ip.trim().split('.');
    final first = int.parse(octets[0]);
    final last = int.parse(octets[3]);

    // Ignore multicast (224.0.0.0 - 239.255.255.255), broadcast (255.x),
    // loopback (127.x), .0 network address, and .255 broadcast address.
    if (first >= 224 || first == 127 || last == 255 || last == 0) {
      return true;
    }
    return false;
  }

  static bool _isUsableMacAddress(String normalizedMac) {
    if (!SharedDevice.isValidMac(normalizedMac)) return false;
    if (normalizedMac == 'FF:FF:FF:FF:FF:FF' ||
        normalizedMac == '00:00:00:00:00:00') {
      return false;
    }
    if (normalizedMac.startsWith('01:00:5E')) return false; // IPv4 multicast
    if (normalizedMac.startsWith('33:33:')) return false; // IPv6 multicast
    return true;
  }

  /// Extracts and normalizes the first valid MAC address found in [text],
  /// typically from single-IP CLI output (`ip neigh show <ip>`, `arp -n <ip>`).
  static String? extractFirstMacFromText(
    String text, {
    bool includeBroadcastAndMulticast = false,
  }) {
    if (text.trim().isEmpty) return null;
    for (final match in _macInTextRegex.allMatches(text)) {
      final raw = match.group(0);
      if (raw == null) continue;
      final normalized = normalizeVariableHexMac(raw);
      if (!SharedDevice.isValidMac(normalized)) continue;
      if (includeBroadcastAndMulticast || _isUsableMacAddress(normalized)) {
        return normalized;
      }
    }
    return null;
  }

  /// Parses Linux `/proc/net/arp` table contents into structured [ArpCacheEntry] items.
  static List<ArpCacheEntry> parseProcNetArp(
    String content, {
    bool includeBroadcastAndMulticast = false,
  }) {
    final entries = <ArpCacheEntry>[];
    final lines = content.split(RegExp(r'\r?\n'));
    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      final entry = _tryParseProcNetArpLine(
        trimmed,
        includeBroadcastAndMulticast: includeBroadcastAndMulticast,
      );
      if (entry != null) {
        entries.add(entry);
      }
    }
    return entries;
  }

  static ArpCacheEntry? _tryParseProcNetArpLine(
    String trimmedLine, {
    required bool includeBroadcastAndMulticast,
  }) {
    final cols = trimmedLine.split(RegExp(r'\s+'));
    if (cols.length < 6) return null;
    final ip = cols[0];
    final hwType = cols[1];
    final flags = cols[2];
    final rawMac = cols[3];
    final device = cols[5];

    if (!isValidIpv4(ip)) return null;
    if (!hwType.toLowerCase().startsWith('0x') ||
        !flags.toLowerCase().startsWith('0x')) {
      return null;
    }

    final flagsVal = int.tryParse(flags.substring(2), radix: 16) ?? 0;
    if (flagsVal == 0) return null; // Incomplete ARP entry

    final mac = normalizeVariableHexMac(rawMac);
    if (!_shouldInclude(ip, mac, includeBroadcastAndMulticast)) {
      return null;
    }

    final arpType = (flagsVal & 0x04) != 0 ? 'static' : 'dynamic';
    return ArpCacheEntry(
      ipAddress: ip,
      macAddress: mac,
      arpType: arpType,
      interfaceName: device,
      rawLine: trimmedLine,
    );
  }

  /// Parses cross-platform OS ARP output (`arp -a`, `arp -an`, `ip neigh show`,
  /// and `/proc/net/arp`) into structured [ArpCacheEntry] records.
  static List<ArpCacheEntry> parse(
    String rawOutput, {
    bool includeBroadcastAndMulticast = false,
  }) {
    final entries = <ArpCacheEntry>[];
    var currentInterface = 'System ARP';

    final lines = rawOutput.split(RegExp(r'\r?\n'));
    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;

      final ifaceMatch = _winIfaceRegex.firstMatch(trimmed);
      if (ifaceMatch != null) {
        final candidateIp = ifaceMatch.group(1) ?? ifaceMatch.group(2);
        if (candidateIp != null && isValidIpv4(candidateIp)) {
          currentInterface = candidateIp;
          continue;
        }
      }

      final winMatch = _winEntryRegex.firstMatch(line);
      if (winMatch != null) {
        final ip = winMatch.group(1)!;
        final mac = normalizeVariableHexMac(winMatch.group(2)!);
        final rawType = winMatch.group(3)!.toLowerCase();
        if (_shouldInclude(ip, mac, includeBroadcastAndMulticast)) {
          entries.add(
            ArpCacheEntry(
              ipAddress: ip,
              macAddress: mac,
              arpType: _normalizeArpType(rawType),
              interfaceName: currentInterface,
              rawLine: trimmed,
            ),
          );
        }
        continue;
      }

      final unixMatch = _unixArpRegex.firstMatch(line);
      if (unixMatch != null) {
        final ip = unixMatch.group(1)!;
        final mac = normalizeVariableHexMac(unixMatch.group(2)!);
        final dev = unixMatch.group(3)!;
        if (_shouldInclude(ip, mac, includeBroadcastAndMulticast)) {
          entries.add(
            ArpCacheEntry(
              ipAddress: ip,
              macAddress: mac,
              arpType: line.toLowerCase().contains('permanent')
                  ? 'static'
                  : 'dynamic',
              interfaceName: dev,
              rawLine: trimmed,
            ),
          );
        }
        continue;
      }

      final ipNeighEntry = _tryParseIpNeighLine(
        trimmed,
        defaultInterface: currentInterface,
        includeBroadcastAndMulticast: includeBroadcastAndMulticast,
      );
      if (ipNeighEntry != null) {
        entries.add(ipNeighEntry);
        continue;
      }

      final procEntry = _tryParseProcNetArpLine(
        trimmed,
        includeBroadcastAndMulticast: includeBroadcastAndMulticast,
      );
      if (procEntry != null) {
        entries.add(procEntry);
      }
    }

    return entries;
  }

  static ArpCacheEntry? _tryParseIpNeighLine(
    String trimmedLine, {
    required String defaultInterface,
    required bool includeBroadcastAndMulticast,
  }) {
    final tokens = trimmedLine.split(RegExp(r'\s+'));
    if (tokens.length < 4) return null;

    final ip = tokens[0];
    if (!isValidIpv4(ip)) return null;

    final lladdrIdx = tokens.indexOf('lladdr');
    if (lladdrIdx < 0 || lladdrIdx + 1 >= tokens.length) return null;

    final mac = normalizeVariableHexMac(tokens[lladdrIdx + 1]);
    if (!_shouldInclude(ip, mac, includeBroadcastAndMulticast)) return null;

    final devIdx = tokens.indexOf('dev');
    final dev = (devIdx >= 0 && devIdx + 1 < tokens.length)
        ? tokens[devIdx + 1]
        : defaultInterface;

    // Neighbor state (e.g. REACHABLE, STALE, DELAY, PERMANENT) is always the
    // final token, skipping optional intermediate flags like "router".
    final state = (tokens.length - 1 > lladdrIdx + 1)
        ? tokens.last.toLowerCase()
        : 'dynamic';

    return ArpCacheEntry(
      ipAddress: ip,
      macAddress: mac,
      arpType: state,
      interfaceName: dev,
      rawLine: trimmedLine,
    );
  }

  /// Parses OS ARP output and indexes entries by [ArpCacheEntry.ipAddress].
  static Map<String, ArpCacheEntry> parseToMap(
    String rawOutput, {
    bool includeBroadcastAndMulticast = false,
  }) {
    final list = parse(
      rawOutput,
      includeBroadcastAndMulticast: includeBroadcastAndMulticast,
    );
    return {for (final entry in list) entry.ipAddress: entry};
  }

  static bool _shouldInclude(
    String ip,
    String mac,
    bool includeBroadcastAndMulticast,
  ) {
    if (!isValidIpv4(ip)) return false;
    if (!SharedDevice.isValidMac(mac)) return false;
    if (includeBroadcastAndMulticast) return true;
    return !isIgnoredBroadcastOrMulticast(ip, mac);
  }

  static String _normalizeArpType(String rawType) {
    if (rawType.contains('dyn')) return 'dynamic';
    if (rawType.contains('stat') || rawType.contains('perm')) return 'static';
    return rawType;
  }

  String _resolveSystemBinary(String binaryName) {
    if (_isWindows) {
      final sysRoot = _environment['SystemRoot'] ?? r'C:\Windows';
      final candidate = '$sysRoot\\System32\\$binaryName.exe';
      if (_fileExists(candidate)) {
        return candidate;
      }
      return binaryName;
    }

    const searchDirs = ['/usr/sbin', '/sbin', '/usr/bin', '/bin'];
    for (final dir in searchDirs) {
      final candidate = '$dir/$binaryName';
      if (_fileExists(candidate)) {
        return candidate;
      }
    }
    return binaryName;
  }

  /// Reads the local operating system ARP / neighbor table.
  Future<List<ArpCacheEntry>> readSystemArpCache({
    bool includeBroadcastAndMulticast = false,
  }) async {
    if (_isLinux) {
      try {
        final ipBin = _resolveSystemBinary('ip');
        final ipNeighResult = await _processRunner(ipBin, const [
          'neigh',
          'show',
        ]);
        if (ipNeighResult.exitCode == 0) {
          final parsed = parse(
            ipNeighResult.stdout.toString(),
            includeBroadcastAndMulticast: includeBroadcastAndMulticast,
          );
          if (parsed.isNotEmpty) return parsed;
        }
      } catch (_) {}

      try {
        final procContent = await _fileReader('/proc/net/arp');
        if (procContent != null && procContent.isNotEmpty) {
          final parsed = parseProcNetArp(
            procContent,
            includeBroadcastAndMulticast: includeBroadcastAndMulticast,
          );
          if (parsed.isNotEmpty) return parsed;
        }
      } catch (_) {}
    }

    try {
      final arpBin = _resolveSystemBinary('arp');
      final result = await _processRunner(
        arpBin,
        _isWindows ? const ['-a'] : const ['-an'],
      );
      if (result.exitCode == 0) {
        return parse(
          result.stdout.toString(),
          includeBroadcastAndMulticast: includeBroadcastAndMulticast,
        );
      }
    } catch (_) {}

    return const [];
  }

  /// Reads the local OS ARP table indexed by IPv4 address.
  Future<Map<String, ArpCacheEntry>> readSystemArpMap({
    bool includeBroadcastAndMulticast = false,
  }) async {
    final entries = await readSystemArpCache(
      includeBroadcastAndMulticast: includeBroadcastAndMulticast,
    );
    return {for (final entry in entries) entry.ipAddress: entry};
  }

  /// Resolves the MAC address for a single IPv4 [ip], optionally priming the
  /// kernel ARP cache with a quick ICMP echo request first.
  Future<String?> resolveMacForIp(
    String ip, {
    bool primeWithPing = true,
    int pingTimeoutMs = 600,
  }) async {
    final cleanIp = ip.trim();
    if (!isValidIpv4(cleanIp)) return null;

    if (primeWithPing) {
      try {
        final pingBin = _resolveSystemBinary('ping');
        final List<String> pingArgs;
        if (_isWindows) {
          pingArgs = ['-n', '1', '-w', '$pingTimeoutMs', cleanIp];
        } else if (_isMacOS) {
          pingArgs = ['-c', '1', '-t', '1', cleanIp];
        } else {
          pingArgs = ['-c', '1', '-W', '1', cleanIp];
        }
        await _processRunner(pingBin, pingArgs);
      } catch (_) {}
    }

    if (_isLinux) {
      try {
        final procContent = await _fileReader('/proc/net/arp');
        if (procContent != null && procContent.isNotEmpty) {
          for (final entry in parseProcNetArp(procContent)) {
            if (entry.ipAddress == cleanIp) {
              return entry.macAddress;
            }
          }
        }
      } catch (_) {}

      try {
        final ipBin = _resolveSystemBinary('ip');
        final ipRes = await _processRunner(ipBin, ['neigh', 'show', cleanIp]);
        if (ipRes.exitCode == 0) {
          final mac = extractFirstMacFromText(ipRes.stdout.toString());
          if (mac != null) return mac;
        }
      } catch (_) {}
    }

    try {
      final arpBin = _resolveSystemBinary('arp');
      final args = _isWindows ? ['-a', cleanIp] : ['-n', cleanIp];
      final res = await _processRunner(arpBin, args);
      if (res.exitCode == 0) {
        final mac = extractFirstMacFromText(res.stdout.toString());
        if (mac != null) return mac;
      }
    } catch (_) {}

    return null;
  }
}
