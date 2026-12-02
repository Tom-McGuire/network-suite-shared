import 'custom_device_category.dart';
import 'device_category.dart';
import 'unified_device_category.dart';

/// Represents a persistent network device identified permanently by its MAC address.
///
/// NOTE: Volatile properties such as IP addresses are intentionally not stored here,
/// because IP addresses dynamically change via DHCP, roaming, or subnet migrations,
/// whereas MAC addresses identify hardware interfaces uniquely and permanently.
class SharedDevice {
  /// Normalized uppercase MAC address in IEEE 802 format (e.g. "00:1A:2B:3C:4D:5E").
  final String macAddress;

  /// User-defined friendly device name (e.g. "Living Room Apple TV", "Tom's Gaming Rig").
  /// This can be updated at any time.
  final String name;

  /// Hardware vendor / manufacturer derived from OUI or user specified (e.g. "Apple, Inc.", "Cisco").
  final String? vendor;

  /// Device category key matching [DeviceCategory.key] (e.g. "pc", "router", "iot").
  final String? deviceType;

  /// Freeform user notes or inventory metadata.
  final String? notes;

  /// Name of the suite application that registered or last updated this entry.
  final String sourceApp;

  /// Timestamp when this device was first recorded.
  final DateTime createdAt;

  /// Timestamp when this device or its name was last modified.
  final DateTime updatedAt;

  /// Whether this device has been flagged as an active IGMP Querier on the network.
  final bool isIgmpQuerier;

  /// Timestamp when an IGMP Query frame from this device was most recently observed.
  final DateTime? lastQuerierSeen;

  /// Detected IGMP version string (e.g. "IGMPv2", "IGMPv3").
  final String? igmpQuerierVersion;

  const SharedDevice({
    required this.macAddress,
    required this.name,
    this.vendor,
    this.deviceType,
    this.notes,
    required this.sourceApp,
    required this.createdAt,
    required this.updatedAt,
    this.isIgmpQuerier = false,
    this.lastQuerierSeen,
    this.igmpQuerierVersion,
  });

  /// Normalizes any common MAC address string format
  /// (e.g. "001122334455", "00-11-22-33-44-55", "0011.2233.4455", "00:11:22:33:44:55")
  /// into canonical uppercase "00:11:22:33:44:55".
  static String normalizeMac(String raw) {
    final clean = raw.replaceAll(RegExp(r'[^0-9A-Fa-f]'), '').toUpperCase();
    if (clean.length != 12) {
      return raw.trim().toUpperCase();
    }
    return List.generate(6, (i) => clean.substring(i * 2, (i * 2) + 2)).join(':');
  }

  /// Validates whether the given string represents a valid 6-byte MAC address.
  static bool isValidMac(String raw) {
    final clean = raw.replaceAll(RegExp(r'[^0-9A-Fa-f]'), '');
    return clean.length == 12 && clean != '000000000000';
  }

  /// Extracts the 3-byte OUI prefix in uppercase (e.g. "00:1A:2B" or "001A2B").
  String get ouiPrefix {
    final clean = macAddress.replaceAll(RegExp(r'[^0-9A-Fa-f]'), '').toUpperCase();
    if (clean.length >= 6) {
      return clean.substring(0, 6);
    }
    return '';
  }

  /// Returns the corresponding [DeviceCategory] enum value.
  DeviceCategory get category => DeviceCategory.fromKey(deviceType);

  /// Resolves the corresponding [UnifiedDeviceCategory], considering custom categories.
  UnifiedDeviceCategory getUnifiedCategory([
    List<CustomDeviceCategory> customCategories = const [],
  ]) {
    return UnifiedDeviceCategory.resolve(
      deviceType,
      customCategories: customCategories,
    );
  }

  /// Evaluates whether [name] is a custom user-assigned name rather than a
  /// generated default placeholder (e.g. "Device 00:1A:2B:3C:4D:5E", raw MAC
  /// address, "Unknown Device", or empty string).
  static bool isCustomName(String name, String macAddress) {
    final clean = name.trim();
    if (clean.isEmpty) return false;
    if (clean.toLowerCase() == 'unknown device') return false;

    final normalizedMac = normalizeMac(macAddress);

    // Matches "Device <MAC>" with colons, dashes, or plain hex
    final devicePrefixRegex =
        RegExp(r'^device\s+([0-9a-fA-F:.-]+)$', caseSensitive: false);
    final match = devicePrefixRegex.firstMatch(clean);
    if (match != null) {
      final embedded = match.group(1)!;
      if (isValidMac(embedded) || normalizeMac(embedded) == normalizedMac) {
        return false;
      }
    }

    // Matches if the name is just a raw MAC address itself
    if (isValidMac(clean) || normalizeMac(clean) == normalizedMac) {
      return false;
    }

    return true;
  }

  /// Whether this device has a custom user-assigned name,
  /// rather than a generated default placeholder (e.g. "Device 00:1A:2B:3C:4D:5E",
  /// raw MAC address, "Unknown Device", or empty string).
  bool get hasCustomName => isCustomName(name, macAddress);

  SharedDevice copyWith({
    String? macAddress,
    String? name,
    String? vendor,
    String? deviceType,
    String? notes,
    String? sourceApp,
    DateTime? createdAt,
    DateTime? updatedAt,
    bool? isIgmpQuerier,
    DateTime? lastQuerierSeen,
    String? igmpQuerierVersion,
    bool clearLastQuerierSeen = false,
    bool clearIgmpQuerierVersion = false,
  }) {
    return SharedDevice(
      macAddress: macAddress != null ? normalizeMac(macAddress) : this.macAddress,
      name: name ?? this.name,
      vendor: vendor ?? this.vendor,
      deviceType: deviceType ?? this.deviceType,
      notes: notes ?? this.notes,
      sourceApp: sourceApp ?? this.sourceApp,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      isIgmpQuerier: isIgmpQuerier ?? this.isIgmpQuerier,
      lastQuerierSeen:
          clearLastQuerierSeen ? null : (lastQuerierSeen ?? this.lastQuerierSeen),
      igmpQuerierVersion: clearIgmpQuerierVersion
          ? null
          : (igmpQuerierVersion ?? this.igmpQuerierVersion),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'mac_address': macAddress,
      'name': name,
      'vendor': vendor,
      'device_type': deviceType,
      'notes': notes,
      'source_app': sourceApp,
      'created_at': createdAt.toUtc().toIso8601String(),
      'updated_at': updatedAt.toUtc().toIso8601String(),
      'is_igmp_querier': isIgmpQuerier ? 1 : 0,
      'last_querier_seen': lastQuerierSeen?.toUtc().toIso8601String(),
      'igmp_querier_version': igmpQuerierVersion,
    };
  }

  factory SharedDevice.fromMap(Map<String, dynamic> map) {
    final rawQuerier = map['is_igmp_querier'];
    final parsedQuerier = rawQuerier is bool
        ? rawQuerier
        : (rawQuerier is num ? rawQuerier != 0 : false);
    final rawLastQuerier = map['last_querier_seen'] as String?;
    final rawType = (map['device_type'] as String?)?.trim().toLowerCase();
    final normalizedType = (rawType != null && rawType.isNotEmpty)
        ? rawType
        : null;

    return SharedDevice(
      macAddress: normalizeMac(map['mac_address'] as String? ?? ''),
      name: (map['name'] as String?)?.trim() ?? 'Unknown Device',
      vendor: map['vendor'] as String?,
      deviceType: normalizedType,
      notes: map['notes'] as String?,
      sourceApp: (map['source_app'] as String?) ?? 'system',
      createdAt: map['created_at'] != null
          ? DateTime.tryParse(map['created_at'] as String) ??
              DateTime.now().toUtc()
          : DateTime.now().toUtc(),
      updatedAt: map['updated_at'] != null
          ? DateTime.tryParse(map['updated_at'] as String) ??
              DateTime.now().toUtc()
          : DateTime.now().toUtc(),
      isIgmpQuerier: parsedQuerier,
      lastQuerierSeen:
          rawLastQuerier != null ? DateTime.tryParse(rawLastQuerier) : null,
      igmpQuerierVersion: map['igmp_querier_version'] as String?,
    );
  }

  @override
  String toString() {
    final querierSuffix = isIgmpQuerier ? ', isIgmpQuerier: true' : '';
    return 'SharedDevice(mac: $macAddress, name: $name, vendor: $vendor, type: $deviceType$querierSuffix)';
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SharedDevice &&
          runtimeType == other.runtimeType &&
          macAddress == other.macAddress;

  @override
  int get hashCode => macAddress.hashCode;
}
