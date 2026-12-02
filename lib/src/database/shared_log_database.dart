import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../models/shared_device.dart';
import '../models/shared_syslog_event.dart';
import 'shared_device_database.dart';
import 'sqlite_helpers.dart';

/// Manages the dedicated cross-process SQLite WAL-mode syslog database (`shared_logs.db`).
///
/// Designed so writer apps (e.g. `Syslog-Server`) can ingest high-volume device
/// logs while companion apps (e.g. `Show-Scout`, `Packet-Scout`, `TShark-Interface`)
/// concurrently read, tail, and query events without UDP port 514 conflicts.
class SharedLogDatabase {
  static SharedLogDatabase? _instance;
  static SharedLogDatabase get instance => _instance ??= SharedLogDatabase();

  /// Default interval at which file-backed connections poll `PRAGMA data_version`
  /// to detect writes committed by *other* OS processes.
  static const Duration defaultExternalChangePollInterval = Duration(
    milliseconds: 500,
  );

  /// Default throttle window for coalescing rapid in-process change notifications.
  static const Duration defaultNotifyThrottleDuration = Duration(
    milliseconds: 100,
  );

  Database? _db;
  String? _databasePath;
  final Duration _pollInterval;
  final CoalescedChangeNotifier _notifier;

  Timer? _externalChangeTimer;
  int? _lastDataVersion;

  SharedLogDatabase({
    Database? customDb,
    String? customPath,
    Duration? pollInterval,
    Duration? notifyThrottleDuration,
  }) : _pollInterval = pollInterval ?? defaultExternalChangePollInterval,
       _notifier = CoalescedChangeNotifier(
         throttleWindow:
             notifyThrottleDuration ?? defaultNotifyThrottleDuration,
       ) {
    if (customDb != null) {
      _db = customDb;
      _initSchema();
    } else if (customPath != null) {
      _databasePath = customPath;
    }
  }

  /// Whether the database is currently open and initialized.
  bool get isInitialized => _db != null;

  /// Absolute filesystem path to the current database file, or `':memory:'`.
  String? get databasePath => _databasePath;

  /// Broadcast stream notifying listeners when log events are inserted or pruned
  /// (both in-process and from external OS processes via `PRAGMA data_version`).
  ///
  /// Notifications are coalesced per microtask and throttled to prevent UI
  /// reload storms during syslog bursts.
  Stream<void> get onLogsChanged => _notifier.stream;

  /// Resolves the canonical shared log database file path inside
  /// [SharedDeviceDatabase.getDefaultDirectoryPath].
  static String getDefaultDatabasePath() {
    return p.join(
      SharedDeviceDatabase.getDefaultDirectoryPath(),
      'shared_logs.db',
    );
  }

  /// Initializes the SQLite database.
  ///
  /// If [dbPath] is provided, it uses that path; otherwise it falls back to
  /// [customPath] or [getDefaultDatabasePath].
  Future<void> init({String? dbPath}) async {
    if (_db != null) return;

    _notifier.reopenIfClosed();

    final targetPath = dbPath ?? _databasePath ?? getDefaultDatabasePath();
    _databasePath = targetPath;

    if (targetPath != ':memory:') {
      final dir = Directory(p.dirname(targetPath));
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
    }

    _db = targetPath == ':memory:'
        ? sqlite3.openInMemory()
        : sqlite3.open(targetPath);
    _initSchema();

    if (targetPath != ':memory:') {
      _startExternalChangeWatcher();
    }
  }

  void _startExternalChangeWatcher() {
    _externalChangeTimer?.cancel();
    _lastDataVersion = _readDataVersion();
    _externalChangeTimer = Timer.periodic(_pollInterval, (_) {
      final version = _readDataVersion();
      if (version == null) return;
      if (_lastDataVersion != null && version != _lastDataVersion) {
        notifyChanged();
      }
      _lastDataVersion = version;
    });
  }

  int? _readDataVersion() {
    final db = _db;
    if (db == null) return null;
    try {
      final rows = db.select('PRAGMA data_version;');
      return rows.isEmpty ? null : rows.first.columnAt(0) as int;
    } catch (_) {
      return null;
    }
  }

  void _initSchema() {
    final db = _db;
    if (db == null) return;

    try {
      db.execute('PRAGMA busy_timeout = 5000;');
      db.execute('PRAGMA journal_mode = WAL;');
      db.execute('PRAGMA synchronous = NORMAL;');
    } catch (_) {
      // In-memory or restricted environments may safely ignore WAL pragma errors
    }

    runImmediateWriteTransaction(db, () {
      db.execute('''
        CREATE TABLE IF NOT EXISTS syslog_events (
          id                INTEGER PRIMARY KEY AUTOINCREMENT,
          received_at_ms    INTEGER NOT NULL,
          device_timestamp  TEXT,
          source_ip         TEXT NOT NULL,
          source_mac        TEXT,
          hostname          TEXT,
          app_name          TEXT,
          facility          INTEGER NOT NULL DEFAULT 1,
          severity          INTEGER NOT NULL DEFAULT 6,
          parsed_port       TEXT,
          message           TEXT NOT NULL,
          raw_payload       TEXT,
          ingested_by       TEXT NOT NULL
        );

        CREATE INDEX IF NOT EXISTS idx_syslog_received_ms ON syslog_events(received_at_ms);
        CREATE INDEX IF NOT EXISTS idx_syslog_source_ip   ON syslog_events(source_ip, received_at_ms);
        CREATE INDEX IF NOT EXISTS idx_syslog_severity    ON syslog_events(severity, received_at_ms);
      ''');
    });
  }

  static const String _insertSql = '''
    INSERT INTO syslog_events (
      received_at_ms, device_timestamp, source_ip, source_mac,
      hostname, app_name, facility, severity, parsed_port,
      message, raw_payload, ingested_by
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
  ''';

  static List<Object?> _eventToInsertParams(SharedSyslogEvent event) {
    final rawMac = event.sourceMac?.trim();
    final normalizedMac = (rawMac != null && rawMac.isNotEmpty)
        ? SharedDevice.normalizeMac(rawMac)
        : null;
    return [
      event.receivedAtMs,
      event.deviceTimestamp,
      event.sourceIp.trim(),
      normalizedMac,
      event.hostname?.trim(),
      event.appName?.trim(),
      event.facility,
      event.severity,
      event.parsedPort?.trim(),
      event.message,
      event.rawPayload,
      event.ingestedBy.trim(),
    ];
  }

  /// Inserts a single syslog event and returns its auto-assigned row `id`.
  ///
  /// **Low-volume API:** intended for occasional or ad-hoc single writes.
  /// High-rate syslog receivers (e.g. UDP 514 listeners) should buffer incoming
  /// messages and call [insertBatch] instead to minimize SQLite write
  /// transactions and cross-process WAL churn.
  Future<int> insertEvent(SharedSyslogEvent event) async {
    final db = _db;
    if (db == null) {
      throw StateError('SharedLogDatabase is not initialized.');
    }

    db.execute(_insertSql, _eventToInsertParams(event));
    final insertedId = db.lastInsertRowId;
    notifyChanged();
    return insertedId;
  }

  /// Inserts a batch of syslog events inside a single `BEGIN IMMEDIATE ... COMMIT`
  /// transaction for high-throughput multi-process writes, emitting at most one
  /// coalesced change notification after commit.
  Future<void> insertBatch(List<SharedSyslogEvent> events) async {
    if (events.isEmpty) return;
    final db = _db;
    if (db == null) {
      throw StateError('SharedLogDatabase is not initialized.');
    }

    runImmediateWriteTransaction(db, () {
      final stmt = db.prepare(_insertSql);
      try {
        for (final event in events) {
          stmt.execute(_eventToInsertParams(event));
        }
      } finally {
        stmt.close();
      }
    });

    notifyChanged();
  }

  /// Returns the highest `id` currently in `syslog_events`, or `0` if empty
  /// or uninitialized.
  Future<int> getLatestEventId() async {
    final db = _db;
    if (db == null) return 0;

    final rows = db.select(
      'SELECT COALESCE(MAX(id), 0) AS max_id FROM syslog_events;',
    );
    return (rows.first['max_id'] as int?) ?? 0;
  }

  /// Returns events with `id > [lastId]` ordered ascending by `id` for live tailing.
  Future<List<SharedSyslogEvent>> getEventsAfterId(
    int lastId, {
    int limit = 500,
    String? sourceIp,
    int? maxSeverity,
  }) async {
    final db = _db;
    if (db == null || limit <= 0) return const [];

    final conditions = <String>['id > ?'];
    final params = <Object?>[lastId];

    if (sourceIp != null && sourceIp.trim().isNotEmpty) {
      conditions.add('source_ip = ?');
      params.add(sourceIp.trim());
    }
    if (maxSeverity != null) {
      conditions.add('severity <= ?');
      params.add(maxSeverity);
    }

    params.add(limit);

    final rows = db.select(
      'SELECT * FROM syslog_events WHERE ${conditions.join(' AND ')} ORDER BY id ASC LIMIT ?;',
      params,
    );
    return rows.map(SharedSyslogEvent.fromRow).toList();
  }

  /// Returns events whose `received_at_ms` falls within `[startMs, endMs]`
  /// (inclusive), ordered chronologically.
  Future<List<SharedSyslogEvent>> getEventsInRange(
    int startMs,
    int endMs, {
    String? sourceIp,
    int? maxSeverity,
    int limit = 5000,
  }) async {
    final db = _db;
    if (db == null || limit <= 0 || endMs < startMs) return const [];

    final conditions = <String>['received_at_ms >= ?', 'received_at_ms <= ?'];
    final params = <Object?>[startMs, endMs];

    if (sourceIp != null && sourceIp.trim().isNotEmpty) {
      conditions.add('source_ip = ?');
      params.add(sourceIp.trim());
    }
    if (maxSeverity != null) {
      conditions.add('severity <= ?');
      params.add(maxSeverity);
    }

    params.add(limit);

    final rows = db.select(
      'SELECT * FROM syslog_events WHERE ${conditions.join(' AND ')} ORDER BY received_at_ms ASC, id ASC LIMIT ?;',
      params,
    );
    return rows.map(SharedSyslogEvent.fromRow).toList();
  }

  /// Returns the most recent events ordered descending by `received_at_ms, id`.
  Future<List<SharedSyslogEvent>> getRecentEvents({
    int limit = 200,
    String? sourceIp,
    int? maxSeverity,
  }) async {
    final db = _db;
    if (db == null || limit <= 0) return const [];

    final conditions = <String>[];
    final params = <Object?>[];

    if (sourceIp != null && sourceIp.trim().isNotEmpty) {
      conditions.add('source_ip = ?');
      params.add(sourceIp.trim());
    }
    if (maxSeverity != null) {
      conditions.add('severity <= ?');
      params.add(maxSeverity);
    }

    final whereClause = conditions.isNotEmpty
        ? 'WHERE ${conditions.join(' AND ')} '
        : '';
    params.add(limit);

    final rows = db.select(
      'SELECT * FROM syslog_events ${whereClause}ORDER BY received_at_ms DESC, id DESC LIMIT ?;',
      params,
    );
    return rows.map(SharedSyslogEvent.fromRow).toList();
  }

  /// Prunes expired rows older than [maxAge] and trims oldest excess rows above
  /// [maxRows] inside a single transaction. Returns the total number of rows removed.
  Future<int> pruneOldEvents({
    Duration maxAge = const Duration(days: 7),
    int maxRows = 250000,
  }) async {
    final db = _db;
    if (db == null) return 0;

    final totalDeleted = runImmediateWriteTransaction(db, () {
      var deleted = 0;

      if (maxAge > Duration.zero) {
        final cutoffMs =
            DateTime.now().toUtc().millisecondsSinceEpoch -
            maxAge.inMilliseconds;
        db.execute('DELETE FROM syslog_events WHERE received_at_ms < ?;', [
          cutoffMs,
        ]);
        deleted += db.updatedRows;
      }

      if (maxRows >= 0) {
        final countRow = db.select(
          'SELECT COUNT(*) AS cnt FROM syslog_events;',
        );
        final count = (countRow.first['cnt'] as int?) ?? 0;
        if (count > maxRows) {
          final excess = count - maxRows;
          db.execute('''
            DELETE FROM syslog_events
            WHERE id IN (
              SELECT id FROM syslog_events
              ORDER BY received_at_ms ASC, id ASC
              LIMIT ?
            );
          ''', [excess]);
          deleted += db.updatedRows;
        }
      }

      return deleted;
    });

    if (totalDeleted > 0) {
      notifyChanged();
    }
    return totalDeleted;
  }

  /// Broadcasts a coalesced in-process change notification to [onLogsChanged] listeners.
  void notifyChanged() {
    _notifier.notify();
  }

  /// Stops the external change watcher, closes the database connection, and
  /// closes the [onLogsChanged] stream controller.
  ///
  /// If this is the cached [instance] singleton, resets it so a subsequent
  /// access creates a fresh instance.
  void dispose() {
    _externalChangeTimer?.cancel();
    _externalChangeTimer = null;
    _db?.close();
    _db = null;
    _notifier.close();
    if (identical(_instance, this)) {
      _instance = null;
    }
  }

  /// Alias for [dispose] matching [SharedDeviceDatabase.close].
  void close() => dispose();
}
