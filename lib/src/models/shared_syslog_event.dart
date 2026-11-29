import 'package:sqlite3/sqlite3.dart';

/// Immutable representation of a syslog event stored in `shared_logs.db`.
class SharedSyslogEvent {
  /// Auto-incremented primary key assigned by SQLite, or `null` before insertion.
  final int? id;

  /// Local PC UTC epoch timestamp in milliseconds when the event was received.
  final int receivedAtMs;

  /// Raw RFC 3164 / RFC 5424 timestamp string reported by the sending device.
  final String? deviceTimestamp;

  /// IPv4 or IPv6 address of the sending host.
  final String sourceIp;

  /// Optional normalized MAC address for joining with `shared_devices.db`.
  final String? sourceMac;

  /// Reported hostname from the syslog header, if present.
  final String? hostname;

  /// Application or tag name from the syslog header (e.g. `"sshd"`, `"LINK"`).
  final String? appName;

  /// RFC 5424 syslog facility code (`0..23`), defaulting to `1` (user-level).
  final int facility;

  /// RFC 5424 syslog severity (`0` = EMERG .. `7` = DEBUG), defaulting to `6` (INFO).
  final int severity;

  /// Optional normalized switch port hint (e.g. `'4'`, `'24'`).
  final String? parsedPort;

  /// Parsed human-readable log message body.
  final String message;

  /// Optional unmodified raw syslog packet payload.
  final String? rawPayload;

  /// Identifier of the suite app that ingested this event (e.g. `'syslog-server'`).
  final String ingestedBy;

  const SharedSyslogEvent({
    this.id,
    required this.receivedAtMs,
    this.deviceTimestamp,
    required this.sourceIp,
    this.sourceMac,
    this.hostname,
    this.appName,
    this.facility = 1,
    this.severity = 6,
    this.parsedPort,
    required this.message,
    this.rawPayload,
    required this.ingestedBy,
  });

  /// UTC [DateTime] derived from [receivedAtMs].
  DateTime get receivedAtUtc =>
      DateTime.fromMillisecondsSinceEpoch(receivedAtMs, isUtc: true);

  /// Local [DateTime] derived from [receivedAtMs].
  DateTime get receivedAt => DateTime.fromMillisecondsSinceEpoch(receivedAtMs);

  SharedSyslogEvent copyWith({
    int? id,
    int? receivedAtMs,
    String? deviceTimestamp,
    String? sourceIp,
    String? sourceMac,
    String? hostname,
    String? appName,
    int? facility,
    int? severity,
    String? parsedPort,
    String? message,
    String? rawPayload,
    String? ingestedBy,
  }) {
    return SharedSyslogEvent(
      id: id ?? this.id,
      receivedAtMs: receivedAtMs ?? this.receivedAtMs,
      deviceTimestamp: deviceTimestamp ?? this.deviceTimestamp,
      sourceIp: sourceIp ?? this.sourceIp,
      sourceMac: sourceMac ?? this.sourceMac,
      hostname: hostname ?? this.hostname,
      appName: appName ?? this.appName,
      facility: facility ?? this.facility,
      severity: severity ?? this.severity,
      parsedPort: parsedPort ?? this.parsedPort,
      message: message ?? this.message,
      rawPayload: rawPayload ?? this.rawPayload,
      ingestedBy: ingestedBy ?? this.ingestedBy,
    );
  }

  /// Serializes this event to a column-keyed map matching `syslog_events`.
  Map<String, dynamic> toMap() {
    return {
      if (id != null) 'id': id,
      'received_at_ms': receivedAtMs,
      'device_timestamp': deviceTimestamp,
      'source_ip': sourceIp,
      'source_mac': sourceMac,
      'hostname': hostname,
      'app_name': appName,
      'facility': facility,
      'severity': severity,
      'parsed_port': parsedPort,
      'message': message,
      'raw_payload': rawPayload,
      'ingested_by': ingestedBy,
    };
  }

  /// Constructs a [SharedSyslogEvent] from a column-keyed [Map].
  factory SharedSyslogEvent.fromMap(Map<String, dynamic> map) {
    return SharedSyslogEvent(
      id: map['id'] as int?,
      receivedAtMs: (map['received_at_ms'] as int?) ?? 0,
      deviceTimestamp: map['device_timestamp'] as String?,
      sourceIp: (map['source_ip'] as String?) ?? '',
      sourceMac: map['source_mac'] as String?,
      hostname: map['hostname'] as String?,
      appName: map['app_name'] as String?,
      facility: (map['facility'] as int?) ?? 1,
      severity: (map['severity'] as int?) ?? 6,
      parsedPort: map['parsed_port'] as String?,
      message: (map['message'] as String?) ?? '',
      rawPayload: map['raw_payload'] as String?,
      ingestedBy: (map['ingested_by'] as String?) ?? 'unknown',
    );
  }

  /// Constructs a [SharedSyslogEvent] directly from a SQLite [Row].
  factory SharedSyslogEvent.fromRow(Row row) {
    return SharedSyslogEvent(
      id: row['id'] as int?,
      receivedAtMs: row['received_at_ms'] as int,
      deviceTimestamp: row['device_timestamp'] as String?,
      sourceIp: row['source_ip'] as String,
      sourceMac: row['source_mac'] as String?,
      hostname: row['hostname'] as String?,
      appName: row['app_name'] as String?,
      facility: (row['facility'] as int?) ?? 1,
      severity: (row['severity'] as int?) ?? 6,
      parsedPort: row['parsed_port'] as String?,
      message: row['message'] as String,
      rawPayload: row['raw_payload'] as String?,
      ingestedBy: row['ingested_by'] as String,
    );
  }

  @override
  String toString() =>
      'SharedSyslogEvent(id: $id, receivedAtMs: $receivedAtMs, sourceIp: $sourceIp, severity: $severity, message: $message)';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SharedSyslogEvent &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          receivedAtMs == other.receivedAtMs &&
          deviceTimestamp == other.deviceTimestamp &&
          sourceIp == other.sourceIp &&
          sourceMac == other.sourceMac &&
          hostname == other.hostname &&
          appName == other.appName &&
          facility == other.facility &&
          severity == other.severity &&
          parsedPort == other.parsedPort &&
          message == other.message &&
          rawPayload == other.rawPayload &&
          ingestedBy == other.ingestedBy;

  @override
  int get hashCode => Object.hash(
    id,
    receivedAtMs,
    deviceTimestamp,
    sourceIp,
    sourceMac,
    hostname,
    appName,
    facility,
    severity,
    parsedPort,
    message,
    rawPayload,
    ingestedBy,
  );
}
