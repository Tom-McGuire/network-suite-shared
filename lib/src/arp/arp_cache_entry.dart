import '../oui/oui_lookup.dart';

/// Represents a parsed operating-system ARP / neighbor cache entry.
class ArpCacheEntry {
  const ArpCacheEntry({
    required this.ipAddress,
    required this.macAddress,
    required this.arpType,
    required this.interfaceName,
    required this.rawLine,
  });

  /// IPv4 address associated with this neighbor entry.
  final String ipAddress;

  /// Normalized uppercase MAC address (`XX:XX:XX:XX:XX:XX`).
  final String macAddress;

  /// Normalized lowercase ARP entry type or neighbor state
  /// (e.g. `'dynamic'`, `'static'`, `'reachable'`, `'stale'`, `'delay'`, `'probe'`, `'permanent'`).
  final String arpType;

  /// Operating system interface name (e.g. `'eth0'`, `'en0'`) or Windows
  /// interface IPv4 address (e.g. `'192.168.1.25'`), or `'System ARP'`.
  final String interfaceName;

  /// Original trimmed line from OS command output or `/proc/net/arp`.
  final String rawLine;

  /// Hardware vendor resolved via [OuiLookup].
  String get vendor => OuiLookup.lookupVendor(macAddress);

  /// Whether this entry represents a static / permanent ARP mapping.
  bool get isStatic => arpType == 'static' || arpType == 'permanent';

  ArpCacheEntry copyWith({
    String? ipAddress,
    String? macAddress,
    String? arpType,
    String? interfaceName,
    String? rawLine,
  }) {
    return ArpCacheEntry(
      ipAddress: ipAddress ?? this.ipAddress,
      macAddress: macAddress ?? this.macAddress,
      arpType: arpType ?? this.arpType,
      interfaceName: interfaceName ?? this.interfaceName,
      rawLine: rawLine ?? this.rawLine,
    );
  }

  @override
  String toString() =>
      'ArpCacheEntry(ip: $ipAddress, mac: $macAddress, type: $arpType, iface: $interfaceName)';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ArpCacheEntry &&
          runtimeType == other.runtimeType &&
          ipAddress == other.ipAddress &&
          macAddress == other.macAddress &&
          arpType == other.arpType &&
          interfaceName == other.interfaceName &&
          rawLine == other.rawLine;

  @override
  int get hashCode =>
      Object.hash(ipAddress, macAddress, arpType, interfaceName, rawLine);
}
