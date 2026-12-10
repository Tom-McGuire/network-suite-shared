import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../database/shared_device_database.dart';
import '../database/sqlite_helpers.dart';
import 'fixture_power_interchange.dart';
import 'fixture_power_models.dart';

/// Manages the dedicated cross-process SQLite WAL-mode fixture power database
/// (`fixture_power.db`).
///
/// Shared across Power Scout, Circuit Scout, Network Suite Launcher, and future
/// power diagnostic tools inside [SharedDeviceDatabase.getDefaultDirectoryPath].
class SharedFixturePowerDatabase {
  static SharedFixturePowerDatabase? _instance;
  static SharedFixturePowerDatabase get instance =>
      _instance ??= SharedFixturePowerDatabase();

  /// Current SQLite `PRAGMA user_version` schema version.
  static const int currentSchemaVersion = 1;

  /// Default interval at which file-backed connections poll `PRAGMA data_version`
  /// to detect writes committed by *other* OS processes.
  static const Duration defaultExternalChangePollInterval = Duration(
    seconds: 1,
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

  SharedFixturePowerDatabase({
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

  /// Broadcast stream notifying listeners when fixtures or telemetry blocks
  /// are added, updated, merged, or removed (both in-process and across OS
  /// processes via `PRAGMA data_version`).
  Stream<void> get onFixturesChanged => _notifier.stream;

  /// Resolves the canonical `fixture_power.db` path inside
  /// [SharedDeviceDatabase.getDefaultDirectoryPath].
  static String getDefaultDatabasePath() {
    return p.join(
      SharedDeviceDatabase.getDefaultDirectoryPath(),
      'fixture_power.db',
    );
  }

  /// Initializes the SQLite database.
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

  int _readUserVersion(Database db) {
    final rows = db.select('PRAGMA user_version;');
    return rows.isEmpty ? 0 : (rows.first.columnAt(0) as int? ?? 0);
  }

  void _initSchema() {
    final db = _db;
    if (db == null) return;

    // Set busy_timeout FIRST so WAL negotiation and migrations wait cleanly
    // across concurrent suite app startups. Always enable foreign_keys per connection.
    try {
      db.execute('PRAGMA busy_timeout = 5000;');
      db.execute('PRAGMA journal_mode = WAL;');
      db.execute('PRAGMA synchronous = NORMAL;');
      db.execute('PRAGMA foreign_keys = ON;');
    } catch (_) {
      // In-memory or restricted environments may safely ignore WAL pragma errors
      try {
        db.execute('PRAGMA foreign_keys = ON;');
      } catch (_) {}
    }

    if (_readUserVersion(db) >= currentSchemaVersion) {
      return;
    }

    runImmediateWriteTransaction(db, () {
      if (_readUserVersion(db) >= currentSchemaVersion) return;

      db.execute('''
        CREATE TABLE IF NOT EXISTS fixtures (
          id TEXT PRIMARY KEY NOT NULL,
          manufacturer TEXT NOT NULL,
          model TEXT NOT NULL,
          mode TEXT NOT NULL,
          category TEXT NOT NULL,
          voltage_band TEXT NOT NULL,
          nominal_voltage_v REAL NOT NULL,
          nominal_frequency_hz REAL NOT NULL DEFAULT 50.0,
          tags_json TEXT NOT NULL DEFAULT '[]',
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL
        );

        CREATE INDEX IF NOT EXISTS idx_fixtures_manufacturer
          ON fixtures(LOWER(manufacturer));
        CREATE INDEX IF NOT EXISTS idx_fixtures_category
          ON fixtures(LOWER(category));
        CREATE INDEX IF NOT EXISTS idx_fixtures_voltage_band
          ON fixtures(voltage_band);
        CREATE INDEX IF NOT EXISTS idx_fixtures_updated_at
          ON fixtures(updated_at);

        CREATE TABLE IF NOT EXISTS fixture_states (
          fixture_id TEXT PRIMARY KEY NOT NULL
            REFERENCES fixtures(id) ON DELETE CASCADE,
          standby_json TEXT,
          mid_load_json TEXT,
          full_load_json TEXT NOT NULL,
          supply_context_json TEXT NOT NULL,
          updated_at TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS fixture_inrush (
          fixture_id TEXT PRIMARY KEY NOT NULL
            REFERENCES fixtures(id) ON DELETE CASCADE,
          i_peak_a REAL NOT NULL,
          i_rms_half_cycle_a REAL NOT NULL,
          pulse_width_t50_ms REAL NOT NULL,
          i2t_100ms_a2s REAL NOT NULL,
          envelope_50ms_json TEXT,
          supply_context_json TEXT NOT NULL,
          updated_at TEXT NOT NULL
        );
      ''');

      db.execute('PRAGMA user_version = $currentSchemaVersion;');
    });
  }

  static String _escapeLike(String input) {
    return input
        .replaceAll(r'\', r'\\')
        .replaceAll('%', r'\%')
        .replaceAll('_', r'\_');
  }

  static List<String> _normalizeTags(List<String> raw) {
    final seen = <String>{};
    final result = <String>[];
    for (final tag in raw) {
      final clean = tag.trim();
      if (clean.isNotEmpty && seen.add(clean.toLowerCase())) {
        result.add(clean);
      }
    }
    return result;
  }

  /// Inserts or updates a [FixturePowerRecord] inside a `BEGIN IMMEDIATE`
  /// transaction using `ON CONFLICT(id) DO UPDATE` (never `INSERT OR REPLACE`,
  /// so child telemetry blocks are never accidentally cascade-deleted).
  ///
  /// When [preserveExistingTelemetry] is `true` (default), omitting `states`
  /// or `inrush` on [record] keeps any existing local block untouched.
  void upsertFixture(
    FixturePowerRecord record, {
    bool preserveExistingTelemetry = true,
  }) {
    final db = _db;
    if (db == null) {
      throw StateError('SharedFixturePowerDatabase is not initialized.');
    }

    runImmediateWriteTransaction(db, () {
      _upsertFixtureNoNotify(
        db,
        record,
        preserveExistingTelemetry: preserveExistingTelemetry,
      );
    });
    notifyChanged();
  }

  void _upsertFixtureNoNotify(
    Database db,
    FixturePowerRecord record, {
    required bool preserveExistingTelemetry,
  }) {
    final id = VoltageBand.normalizeFixtureId(record.id);
    if (id.isEmpty) {
      throw ArgumentError.value(record.id, 'record.id', 'must not be empty');
    }
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final createdIso = record.createdAt.toUtc().toIso8601String();
    final cleanTags = _normalizeTags(record.tags);

    // IMPORTANT: Always use ON CONFLICT(id) DO UPDATE — never INSERT OR REPLACE
    // because ON DELETE CASCADE would wipe fixture_states and fixture_inrush.
    db.execute('''
      INSERT INTO fixtures (
        id, manufacturer, model, mode, category, voltage_band,
        nominal_voltage_v, nominal_frequency_hz, tags_json, created_at, updated_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(id) DO UPDATE SET
        manufacturer = excluded.manufacturer,
        model = excluded.model,
        mode = excluded.mode,
        category = excluded.category,
        voltage_band = excluded.voltage_band,
        nominal_voltage_v = excluded.nominal_voltage_v,
        nominal_frequency_hz = excluded.nominal_frequency_hz,
        tags_json = excluded.tags_json,
        updated_at = excluded.updated_at
    ''', [
      id,
      record.manufacturer.trim(),
      record.model.trim(),
      record.mode.trim(),
      record.category.trim(),
      record.voltageBand.key,
      record.nominalVoltageV,
      record.nominalFrequencyHz,
      jsonEncode(cleanTags),
      createdIso,
      nowIso,
    ]);

    if (record.states != null) {
      _upsertStatesNoNotify(db, id, record.states!, nowIso);
    } else if (!preserveExistingTelemetry) {
      db.execute('DELETE FROM fixture_states WHERE fixture_id = ?;', [id]);
    }

    if (record.inrush != null) {
      _upsertInrushNoNotify(db, id, record.inrush!, nowIso);
    } else if (!preserveExistingTelemetry) {
      db.execute('DELETE FROM fixture_inrush WHERE fixture_id = ?;', [id]);
    }
  }

  void _upsertStatesNoNotify(
    Database db,
    String fixtureId,
    FixtureStateTelemetry states,
    String nowIso,
  ) {
    db.execute('''
      INSERT INTO fixture_states (
        fixture_id, standby_json, mid_load_json, full_load_json,
        supply_context_json, updated_at
      ) VALUES (?, ?, ?, ?, ?, ?)
      ON CONFLICT(fixture_id) DO UPDATE SET
        standby_json = excluded.standby_json,
        mid_load_json = excluded.mid_load_json,
        full_load_json = excluded.full_load_json,
        supply_context_json = excluded.supply_context_json,
        updated_at = excluded.updated_at
    ''', [
      fixtureId,
      states.standby != null ? jsonEncode(states.standby!.toJson()) : null,
      states.midLoad != null ? jsonEncode(states.midLoad!.toJson()) : null,
      jsonEncode(states.fullLoad.toJson()),
      jsonEncode(states.supplyContext.toJson()),
      nowIso,
    ]);
  }

  void _upsertInrushNoNotify(
    Database db,
    String fixtureId,
    FixtureInrushTelemetry inrush,
    String nowIso,
  ) {
    db.execute('''
      INSERT INTO fixture_inrush (
        fixture_id, i_peak_a, i_rms_half_cycle_a, pulse_width_t50_ms,
        i2t_100ms_a2s, envelope_50ms_json, supply_context_json, updated_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(fixture_id) DO UPDATE SET
        i_peak_a = excluded.i_peak_a,
        i_rms_half_cycle_a = excluded.i_rms_half_cycle_a,
        pulse_width_t50_ms = excluded.pulse_width_t50_ms,
        i2t_100ms_a2s = excluded.i2t_100ms_a2s,
        envelope_50ms_json = excluded.envelope_50ms_json,
        supply_context_json = excluded.supply_context_json,
        updated_at = excluded.updated_at
    ''', [
      fixtureId,
      inrush.iPeakA,
      inrush.iRmsHalfCycleA,
      inrush.pulseWidthT50Ms,
      inrush.i2t100msA2s,
      inrush.envelope50msA != null ? jsonEncode(inrush.envelope50msA) : null,
      jsonEncode(inrush.supplyContext.toJson()),
      nowIso,
    ]);
  }

  /// Updates top-level fixture display metadata without modifying or
  /// cascade-deleting `fixture_states` or `fixture_inrush`.
  ///
  /// Returns `true` if a matching fixture row was updated.
  bool updateFixtureMetadata(
    String id, {
    String? manufacturer,
    String? model,
    String? mode,
    String? category,
    VoltageBand? voltageBand,
    double? nominalVoltageV,
    double? nominalFrequencyHz,
    List<String>? tags,
  }) {
    final db = _db;
    if (db == null) return false;

    final normalizedId = VoltageBand.normalizeFixtureId(id);
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final updates = <String>['updated_at = ?'];
    final params = <Object?>[nowIso];

    if (manufacturer != null) {
      updates.add('manufacturer = ?');
      params.add(manufacturer.trim());
    }
    if (model != null) {
      updates.add('model = ?');
      params.add(model.trim());
    }
    if (mode != null) {
      updates.add('mode = ?');
      params.add(mode.trim());
    }
    if (category != null) {
      updates.add('category = ?');
      params.add(category.trim());
    }
    if (voltageBand != null) {
      updates.add('voltage_band = ?');
      params.add(voltageBand.key);
    }
    if (nominalVoltageV != null) {
      updates.add('nominal_voltage_v = ?');
      params.add(nominalVoltageV);
    }
    if (nominalFrequencyHz != null) {
      updates.add('nominal_frequency_hz = ?');
      params.add(nominalFrequencyHz);
    }
    if (tags != null) {
      updates.add('tags_json = ?');
      params.add(jsonEncode(_normalizeTags(tags)));
    }

    params.add(normalizedId);

    final updated = runImmediateWriteTransaction(db, () {
      db.execute(
        'UPDATE fixtures SET ${updates.join(', ')} WHERE id = ?;',
        params,
      );
      return db.updatedRows > 0;
    });

    if (updated) {
      notifyChanged();
    }
    return updated;
  }

  /// Attaches or updates the steady-state telemetry block on an existing fixture.
  ///
  /// Throws [StateError] if the fixture does not exist, or [ArgumentError] if
  /// [captureVoltageBand] (or `states.supplyContext.measuredVoltageV`) conflicts
  /// with the fixture's stored [VoltageBand] (cross-voltage merge guard).
  void mergeStatesBlock(
    String fixtureId,
    FixtureStateTelemetry states, {
    VoltageBand? captureVoltageBand,
  }) {
    final db = _db;
    if (db == null) {
      throw StateError('SharedFixturePowerDatabase is not initialized.');
    }
    final normalizedId = VoltageBand.normalizeFixtureId(fixtureId);
    final nowIso = DateTime.now().toUtc().toIso8601String();

    runImmediateWriteTransaction(db, () {
      final existing = _getFixtureByIdInternal(db, normalizedId);
      if (existing == null) {
        throw StateError('Fixture "$normalizedId" does not exist.');
      }
      final inferredBand =
          captureVoltageBand ??
          (states.supplyContext.measuredVoltageV != null
              ? VoltageBand.fromMeasuredVoltage(
                  states.supplyContext.measuredVoltageV!,
                )
              : null);
      if (inferredBand != null && inferredBand != existing.voltageBand) {
        throw ArgumentError(
          'Cross-voltage merge blocked: cannot attach ${inferredBand.key} '
          'steady-state telemetry to ${existing.voltageBand.key} fixture '
          '"$normalizedId". Save as a separate voltage variant instead.',
        );
      }

      _upsertStatesNoNotify(db, normalizedId, states, nowIso);
      db.execute(
        'UPDATE fixtures SET updated_at = ? WHERE id = ?;',
        [nowIso, normalizedId],
      );
    });

    notifyChanged();
  }

  /// Attaches or updates the cold-start inrush telemetry block on an existing
  /// fixture without disturbing `fixture_states`.
  ///
  /// Throws [StateError] if the fixture does not exist, or [ArgumentError] if
  /// [captureVoltageBand] (or `inrush.supplyContext.measuredVoltageV`) conflicts
  /// with the fixture's stored [VoltageBand] (cross-voltage merge guard).
  void mergeInrushBlock(
    String fixtureId,
    FixtureInrushTelemetry inrush, {
    VoltageBand? captureVoltageBand,
  }) {
    final db = _db;
    if (db == null) {
      throw StateError('SharedFixturePowerDatabase is not initialized.');
    }
    final normalizedId = VoltageBand.normalizeFixtureId(fixtureId);
    final nowIso = DateTime.now().toUtc().toIso8601String();

    runImmediateWriteTransaction(db, () {
      final existing = _getFixtureByIdInternal(db, normalizedId);
      if (existing == null) {
        throw StateError('Fixture "$normalizedId" does not exist.');
      }
      final inferredBand =
          captureVoltageBand ??
          (inrush.supplyContext.measuredVoltageV != null
              ? VoltageBand.fromMeasuredVoltage(
                  inrush.supplyContext.measuredVoltageV!,
                )
              : null);
      if (inferredBand != null && inferredBand != existing.voltageBand) {
        throw ArgumentError(
          'Cross-voltage merge blocked: cannot attach ${inrush.supplyContext.measuredVoltageV != null ? "${inferredBand.key} (${inrush.supplyContext.measuredVoltageV}V)" : inferredBand.key} '
          'inrush telemetry to ${existing.voltageBand.key} fixture '
          '"$normalizedId". Save as a separate voltage variant instead.',
        );
      }

      _upsertInrushNoNotify(db, normalizedId, inrush, nowIso);
      db.execute(
        'UPDATE fixtures SET updated_at = ? WHERE id = ?;',
        [nowIso, normalizedId],
      );
    });

    notifyChanged();
  }

  /// Removes the `fixture_states` block from [fixtureId] while keeping the
  /// fixture row and any `fixture_inrush` block intact.
  bool clearStatesBlock(String fixtureId) {
    final db = _db;
    if (db == null) return false;
    final normalizedId = VoltageBand.normalizeFixtureId(fixtureId);
    final nowIso = DateTime.now().toUtc().toIso8601String();

    final cleared = runImmediateWriteTransaction(db, () {
      db.execute(
        'DELETE FROM fixture_states WHERE fixture_id = ?;',
        [normalizedId],
      );
      final changed = db.updatedRows > 0;
      if (changed) {
        db.execute(
          'UPDATE fixtures SET updated_at = ? WHERE id = ?;',
          [nowIso, normalizedId],
        );
      }
      return changed;
    });

    if (cleared) notifyChanged();
    return cleared;
  }

  /// Removes the `fixture_inrush` block from [fixtureId] while keeping the
  /// fixture row and any `fixture_states` block intact.
  bool clearInrushBlock(String fixtureId) {
    final db = _db;
    if (db == null) return false;
    final normalizedId = VoltageBand.normalizeFixtureId(fixtureId);
    final nowIso = DateTime.now().toUtc().toIso8601String();

    final cleared = runImmediateWriteTransaction(db, () {
      db.execute(
        'DELETE FROM fixture_inrush WHERE fixture_id = ?;',
        [normalizedId],
      );
      final changed = db.updatedRows > 0;
      if (changed) {
        db.execute(
          'UPDATE fixtures SET updated_at = ? WHERE id = ?;',
          [nowIso, normalizedId],
        );
      }
      return changed;
    });

    if (cleared) notifyChanged();
    return cleared;
  }

  /// Deletes a fixture by [id] (cascading to `fixture_states` and `fixture_inrush`).
  bool deleteFixture(String id) => deleteFixtures([id]) > 0;

  /// Deletes multiple fixtures inside a single `BEGIN IMMEDIATE` transaction
  /// (cascading to child telemetry tables) and emits at most one notification.
  int deleteFixtures(List<String> ids) {
    final db = _db;
    if (db == null || ids.isEmpty) return 0;

    final deleted = runImmediateWriteTransaction(db, () {
      var count = 0;
      final stmt = db.prepare('DELETE FROM fixtures WHERE id = ?;');
      try {
        for (final id in ids) {
          final normalized = VoltageBand.normalizeFixtureId(id);
          if (normalized.isEmpty) continue;
          stmt.execute([normalized]);
          count += db.updatedRows;
        }
      } finally {
        stmt.close();
      }
      return count;
    });

    if (deleted > 0) notifyChanged();
    return deleted;
  }

  /// Retrieves a single fixture and its optional telemetry blocks by [id].
  FixturePowerRecord? getFixtureById(String id) {
    final db = _db;
    if (db == null) return null;
    return _getFixtureByIdInternal(db, VoltageBand.normalizeFixtureId(id));
  }

  static const String _selectJoinedSql = '''
    SELECT
      f.id AS f_id,
      f.manufacturer AS f_manufacturer,
      f.model AS f_model,
      f.mode AS f_mode,
      f.category AS f_category,
      f.voltage_band AS f_voltage_band,
      f.nominal_voltage_v AS f_nominal_voltage_v,
      f.nominal_frequency_hz AS f_nominal_frequency_hz,
      f.tags_json AS f_tags_json,
      f.created_at AS f_created_at,
      f.updated_at AS f_updated_at,
      s.fixture_id AS s_fixture_id,
      s.standby_json AS s_standby_json,
      s.mid_load_json AS s_mid_load_json,
      s.full_load_json AS s_full_load_json,
      s.supply_context_json AS s_supply_context_json,
      s.updated_at AS s_updated_at,
      i.fixture_id AS i_fixture_id,
      i.i_peak_a AS i_peak_a,
      i.i_rms_half_cycle_a AS i_rms_half_cycle_a,
      i.pulse_width_t50_ms AS i_pulse_width_t50_ms,
      i.i2t_100ms_a2s AS i_i2t_100ms_a2s,
      i.envelope_50ms_json AS i_envelope_50ms_json,
      i.supply_context_json AS i_supply_context_json,
      i.updated_at AS i_updated_at
    FROM fixtures f
    LEFT JOIN fixture_states s ON s.fixture_id = f.id
    LEFT JOIN fixture_inrush i ON i.fixture_id = f.id
  ''';

  FixturePowerRecord? _getFixtureByIdInternal(Database db, String normalizedId) {
    if (normalizedId.isEmpty) return null;
    final rows = db.select(
      '$_selectJoinedSql WHERE f.id = ? LIMIT 1;',
      [normalizedId],
    );
    if (rows.isEmpty) return null;
    return _rowToRecord(rows.first);
  }

  /// Queries fixtures with optional search, manufacturer/category/voltage-band
  /// filters, telemetry completeness filtering, and allow-listed sorting.
  List<FixturePowerRecord> getFixtures({
    String? query,
    String? manufacturer,
    String? category,
    VoltageBand? voltageBand,
    FixtureCompletenessFilter completeness = FixtureCompletenessFilter.all,
    String sortBy = 'updated_at',
    bool ascending = false,
  }) {
    final db = _db;
    if (db == null) return const [];

    final conditions = <String>[];
    final params = <Object?>[];

    if (query != null && query.trim().isNotEmpty) {
      final escaped = '%${_escapeLike(query.trim().toLowerCase())}%';
      conditions.add(
        "(LOWER(f.id) LIKE ? ESCAPE '\\' "
        "OR LOWER(f.manufacturer) LIKE ? ESCAPE '\\' "
        "OR LOWER(f.model) LIKE ? ESCAPE '\\' "
        "OR LOWER(f.mode) LIKE ? ESCAPE '\\' "
        "OR LOWER(f.category) LIKE ? ESCAPE '\\' "
        "OR LOWER(f.tags_json) LIKE ? ESCAPE '\\')",
      );
      params.addAll([escaped, escaped, escaped, escaped, escaped, escaped]);
    }

    if (manufacturer != null &&
        manufacturer.trim().isNotEmpty &&
        manufacturer.trim().toLowerCase() != 'all') {
      conditions.add('LOWER(f.manufacturer) = ?');
      params.add(manufacturer.trim().toLowerCase());
    }

    if (category != null &&
        category.trim().isNotEmpty &&
        category.trim().toLowerCase() != 'all') {
      conditions.add('LOWER(f.category) = ?');
      params.add(category.trim().toLowerCase());
    }

    if (voltageBand != null) {
      conditions.add('f.voltage_band = ?');
      params.add(voltageBand.key);
    }

    switch (completeness) {
      case FixtureCompletenessFilter.all:
        break;
      case FixtureCompletenessFilter.complete:
        conditions.add('s.fixture_id IS NOT NULL AND i.fixture_id IS NOT NULL');
        break;
      case FixtureCompletenessFilter.statesOnly:
        conditions.add('s.fixture_id IS NOT NULL AND i.fixture_id IS NULL');
        break;
      case FixtureCompletenessFilter.inrushOnly:
        conditions.add('s.fixture_id IS NULL AND i.fixture_id IS NOT NULL');
        break;
    }

    final whereClause = conditions.isNotEmpty
        ? 'WHERE ${conditions.join(' AND ')}'
        : '';
    final dir = ascending ? 'ASC' : 'DESC';

    // Explicit allow-list to prevent SQL injection
    final sortExpressions = <String, String>{
      'updated_at': 'f.updated_at $dir',
      'created_at': 'f.created_at $dir',
      'manufacturer': 'LOWER(f.manufacturer) $dir, LOWER(f.model) ASC',
      'model': 'LOWER(f.model) $dir, LOWER(f.manufacturer) ASC',
      'category': 'LOWER(f.category) $dir, LOWER(f.manufacturer) ASC',
      'voltage_band': 'f.voltage_band $dir, LOWER(f.manufacturer) ASC',
      'full_load_w':
          "COALESCE(CAST(json_extract(s.full_load_json, '\$.active_power_w') AS REAL), -1) $dir",
      'inrush_peak': 'COALESCE(i.i_peak_a, -1) $dir',
    };
    final orderClause = sortExpressions[sortBy] ?? 'f.updated_at $dir';

    final rows = db.select(
      '$_selectJoinedSql $whereClause ORDER BY $orderClause;',
      params,
    );
    return rows.map(_rowToRecord).toList();
  }

  /// Returns distinct manufacturer names sorted alphabetically.
  List<String> getDistinctManufacturers() {
    final db = _db;
    if (db == null) return const [];
    final rows = db.select(
      'SELECT DISTINCT manufacturer FROM fixtures ORDER BY LOWER(manufacturer) ASC;',
    );
    return rows.map((r) => r['manufacturer'] as String).toList();
  }

  /// Returns distinct category names sorted alphabetically.
  List<String> getDistinctCategories() {
    final db = _db;
    if (db == null) return const [];
    final rows = db.select(
      'SELECT DISTINCT category FROM fixtures ORDER BY LOWER(category) ASC;',
    );
    return rows.map((r) => r['category'] as String).toList();
  }

  /// Returns the set of [VoltageBand]s currently present in the database
  /// (used by Circuit Scout & Launcher to auto-enable `277V` when present).
  Set<VoltageBand> getAvailableVoltageBands() {
    final db = _db;
    if (db == null) return const {};
    final rows = db.select('SELECT DISTINCT voltage_band FROM fixtures;');
    final bands = <VoltageBand>{};
    for (final row in rows) {
      final parsed = VoltageBand.tryFromKey(row['voltage_band'] as String?);
      if (parsed != null) bands.add(parsed);
    }
    return bands;
  }

  /// Returns the total number of fixtures stored in `fixture_power.db`.
  int getFixtureCount() {
    final db = _db;
    if (db == null) return 0;
    final rows = db.select('SELECT COUNT(*) AS cnt FROM fixtures;');
    return (rows.first['cnt'] as int?) ?? 0;
  }

  /// Performs a read-only dry-run analysis of [incomingRecords] against the
  /// local database so UIs can preview new fixtures, auto-fillable missing
  /// blocks, cross-voltage mismatches, and telemetry conflicts before committing.
  FixtureImportAnalysis analyzeImport(List<FixturePowerRecord> incomingRecords) {
    final db = _db;
    if (db == null) {
      throw StateError('SharedFixturePowerDatabase is not initialized.');
    }

    final items = <FixtureImportItemAnalysis>[];
    for (final incoming in incomingRecords) {
      final normalizedId = VoltageBand.normalizeFixtureId(incoming.id);
      final existing = _getFixtureByIdInternal(db, normalizedId);
      items.add(_classifyIncoming(incoming, existing));
    }
    return FixtureImportAnalysis(
      items: List<FixtureImportItemAnalysis>.unmodifiable(items),
    );
  }

  FixtureImportItemAnalysis _classifyIncoming(
    FixturePowerRecord incoming,
    FixturePowerRecord? existing,
  ) {
    if (existing == null) {
      return FixtureImportItemAnalysis(
        incoming: incoming,
        existing: null,
        status: FixtureImportStatus.newFixture,
        statesConflict: false,
        inrushConflict: false,
        canFillMissingStates: incoming.hasStates,
        canFillMissingInrush: incoming.hasInrush,
      );
    }

    if (existing.voltageBand != incoming.voltageBand) {
      return FixtureImportItemAnalysis(
        incoming: incoming,
        existing: existing,
        status: FixtureImportStatus.voltageBandMismatch,
        statesConflict: false,
        inrushConflict: false,
        canFillMissingStates: false,
        canFillMissingInrush: false,
        message:
            'Voltage band mismatch: local fixture is ${existing.voltageBand.key}, '
            'incoming is ${incoming.voltageBand.key}. Import as a separate voltage variant.',
      );
    }

    final statesConflict = existing.hasStates && incoming.hasStates;
    final inrushConflict = existing.hasInrush && incoming.hasInrush;
    final canFillStates = !existing.hasStates && incoming.hasStates;
    final canFillInrush = !existing.hasInrush && incoming.hasInrush;

    if (!statesConflict && !inrushConflict && (canFillStates || canFillInrush)) {
      return FixtureImportItemAnalysis(
        incoming: incoming,
        existing: existing,
        status: FixtureImportStatus.mergeMissingBlock,
        statesConflict: false,
        inrushConflict: false,
        canFillMissingStates: canFillStates,
        canFillMissingInrush: canFillInrush,
        message: canFillInrush && canFillStates
            ? 'Adds missing steady-state and inrush blocks.'
            : (canFillInrush
                  ? 'Adds missing inrush telemetry block while preserving local states.'
                  : 'Adds missing steady-state telemetry block while preserving local inrush.'),
      );
    }

    return FixtureImportItemAnalysis(
      incoming: incoming,
      existing: existing,
      status: FixtureImportStatus.conflict,
      statesConflict: statesConflict,
      inrushConflict: inrushConflict,
      canFillMissingStates: canFillStates,
      canFillMissingInrush: canFillInrush,
      message: 'Existing ${existing.voltageBand.key} fixture already contains '
          'overlapping telemetry data.',
    );
  }

  /// Atomically imports [incomingRecords] inside a single `BEGIN IMMEDIATE`
  /// transaction, applying smart-merge and cross-voltage guard rules and
  /// emitting at most one coalesced [onFixturesChanged] notification.
  ///
  /// Per-fixture overrides can be passed in [decisions] keyed by normalized
  /// `fixture.id`.
  FixtureImportSummary importRecords(
    List<FixturePowerRecord> incomingRecords, {
    Map<String, FixtureImportDecision> decisions = const {},
    FixtureConflictResolution defaultConflictResolution =
        FixtureConflictResolution.keepLocal,
  }) {
    final db = _db;
    if (db == null) {
      throw StateError('SharedFixturePowerDatabase is not initialized.');
    }
    if (incomingRecords.isEmpty) {
      return const FixtureImportSummary(
        insertedCount: 0,
        mergedCount: 0,
        overwrittenCount: 0,
        variantCount: 0,
        skippedCount: 0,
      );
    }

    final normalizedDecisions = <String, FixtureImportDecision>{
      for (final entry in decisions.entries)
        VoltageBand.normalizeFixtureId(entry.key): entry.value,
    };

    var inserted = 0;
    var merged = 0;
    var overwritten = 0;
    var variants = 0;
    var skipped = 0;

    runImmediateWriteTransaction(db, () {
      final nowIso = DateTime.now().toUtc().toIso8601String();

      for (final incoming in incomingRecords) {
        final normalizedId = VoltageBand.normalizeFixtureId(incoming.id);
        final existing = _getFixtureByIdInternal(db, normalizedId);
        final analysis = _classifyIncoming(incoming, existing);
        final decision = normalizedDecisions[normalizedId];

        switch (analysis.status) {
          case FixtureImportStatus.newFixture:
            if (decision?.resolution == FixtureConflictResolution.keepLocal) {
              skipped++;
            } else {
              _upsertFixtureNoNotify(
                db,
                incoming,
                preserveExistingTelemetry: true,
              );
              inserted++;
            }
            break;

          case FixtureImportStatus.voltageBandMismatch:
            // Cross-voltage merge is always blocked; only variant import is permitted.
            if (decision?.resolution ==
                FixtureConflictResolution.importAsVariant) {
              final variant = _buildUniqueVariant(
                db,
                incoming,
                suffix: decision?.variantSuffix ?? incoming.voltageBand.key,
              );
              _upsertFixtureNoNotify(
                db,
                variant,
                preserveExistingTelemetry: true,
              );
              variants++;
            } else {
              skipped++;
            }
            break;

          case FixtureImportStatus.mergeMissingBlock:
            final resolution =
                decision?.resolution ??
                FixtureConflictResolution.mergeMissingBlocks;
            switch (resolution) {
              case FixtureConflictResolution.mergeMissingBlocks:
                if (analysis.canFillMissingStates && incoming.states != null) {
                  _upsertStatesNoNotify(db, normalizedId, incoming.states!, nowIso);
                }
                if (analysis.canFillMissingInrush && incoming.inrush != null) {
                  _upsertInrushNoNotify(db, normalizedId, incoming.inrush!, nowIso);
                }
                db.execute(
                  'UPDATE fixtures SET updated_at = ? WHERE id = ?;',
                  [nowIso, normalizedId],
                );
                merged++;
                break;
              case FixtureConflictResolution.overwriteWithIncoming:
                _upsertFixtureNoNotify(
                  db,
                  incoming,
                  preserveExistingTelemetry: true,
                );
                overwritten++;
                break;
              case FixtureConflictResolution.importAsVariant:
                final variant = _buildUniqueVariant(
                  db,
                  incoming,
                  suffix: decision?.variantSuffix ?? 'variant',
                );
                _upsertFixtureNoNotify(
                  db,
                  variant,
                  preserveExistingTelemetry: true,
                );
                variants++;
                break;
              case FixtureConflictResolution.keepLocal:
                skipped++;
                break;
            }
            break;

          case FixtureImportStatus.conflict:
            final resolution = decision?.resolution ?? defaultConflictResolution;
            switch (resolution) {
              case FixtureConflictResolution.overwriteWithIncoming:
                _upsertFixtureNoNotify(
                  db,
                  incoming,
                  preserveExistingTelemetry: true,
                );
                overwritten++;
                break;
              case FixtureConflictResolution.mergeMissingBlocks:
                var filledAny = false;
                if (analysis.canFillMissingStates && incoming.states != null) {
                  _upsertStatesNoNotify(db, normalizedId, incoming.states!, nowIso);
                  filledAny = true;
                }
                if (analysis.canFillMissingInrush && incoming.inrush != null) {
                  _upsertInrushNoNotify(db, normalizedId, incoming.inrush!, nowIso);
                  filledAny = true;
                }
                if (filledAny) {
                  db.execute(
                    'UPDATE fixtures SET updated_at = ? WHERE id = ?;',
                    [nowIso, normalizedId],
                  );
                  merged++;
                } else {
                  skipped++;
                }
                break;
              case FixtureConflictResolution.importAsVariant:
                final variant = _buildUniqueVariant(
                  db,
                  incoming,
                  suffix: decision?.variantSuffix ?? 'variant',
                );
                _upsertFixtureNoNotify(
                  db,
                  variant,
                  preserveExistingTelemetry: true,
                );
                variants++;
                break;
              case FixtureConflictResolution.keepLocal:
                skipped++;
                break;
            }
            break;
        }
      }
    });

    final summary = FixtureImportSummary(
      insertedCount: inserted,
      mergedCount: merged,
      overwrittenCount: overwritten,
      variantCount: variants,
      skippedCount: skipped,
    );
    if (summary.totalWritten > 0) {
      notifyChanged();
    }
    return summary;
  }

  /// Decodes a `.fixture.json` or `.fixturepack.json` string and imports its
  /// records atomically using [importRecords].
  FixtureImportSummary importJson(
    String jsonString, {
    Map<String, FixtureImportDecision> decisions = const {},
    FixtureConflictResolution defaultConflictResolution =
        FixtureConflictResolution.keepLocal,
  }) {
    final records = FixturePowerInterchange.decodeAny(jsonString);
    return importRecords(
      records,
      decisions: decisions,
      defaultConflictResolution: defaultConflictResolution,
    );
  }

  FixturePowerRecord _buildUniqueVariant(
    Database db,
    FixturePowerRecord incoming, {
    required String suffix,
  }) {
    final cleanSuffix = suffix.trim().isEmpty ? 'variant' : suffix.trim();
    final slugSuffix = cleanSuffix
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    final baseId = VoltageBand.normalizeFixtureId(incoming.id);
    var candidateId = '$baseId-${slugSuffix.isEmpty ? 'variant' : slugSuffix}';
    var counter = 2;
    while (_getFixtureByIdInternal(db, candidateId) != null) {
      candidateId = '$baseId-${slugSuffix.isEmpty ? 'variant' : slugSuffix}-$counter';
      counter++;
    }
    return incoming.copyWith(
      id: candidateId,
      mode: '${incoming.mode} ($cleanSuffix)',
    );
  }

  FixturePowerRecord _rowToRecord(Row row) {
    final rawBand = row['f_voltage_band'] as String?;
    final nominalV = (row['f_nominal_voltage_v'] as num).toDouble();
    final voltageBand = VoltageBand.fromKey(rawBand, fallbackVoltageV: nominalV);

    final rawTagsJson = row['f_tags_json'] as String? ?? '[]';
    final tags = <String>[];
    try {
      final decoded = jsonDecode(rawTagsJson);
      if (decoded is List) {
        for (final item in decoded) {
          final s = item?.toString().trim() ?? '';
          if (s.isNotEmpty) tags.add(s);
        }
      }
    } catch (_) {}

    FixtureStateTelemetry? states;
    if (row['s_fixture_id'] != null) {
      final supplyMap =
          jsonDecode(row['s_supply_context_json'] as String)
              as Map<String, dynamic>;
      final fullMap =
          jsonDecode(row['s_full_load_json'] as String) as Map<String, dynamic>;
      final rawStandby = row['s_standby_json'] as String?;
      final rawMid = row['s_mid_load_json'] as String?;
      final sUpdated =
          DateTime.tryParse(row['s_updated_at'] as String)?.toUtc() ??
          DateTime.now().toUtc();

      states = FixtureStateTelemetry(
        supplyContext: FixtureStateSupplyContext.fromJson(supplyMap),
        standby: rawStandby != null
            ? FixtureLoadState.fromJson(
                jsonDecode(rawStandby) as Map<String, dynamic>,
              )
            : null,
        midLoad: rawMid != null
            ? FixtureLoadState.fromJson(
                jsonDecode(rawMid) as Map<String, dynamic>,
              )
            : null,
        fullLoad: FixtureLoadState.fromJson(fullMap),
        updatedAt: sUpdated,
      );
    }

    FixtureInrushTelemetry? inrush;
    if (row['i_fixture_id'] != null) {
      final supplyMap =
          jsonDecode(row['i_supply_context_json'] as String)
              as Map<String, dynamic>;
      final rawEnv = row['i_envelope_50ms_json'] as String?;
      List<double>? envelope;
      if (rawEnv != null) {
        final decodedEnv = jsonDecode(rawEnv);
        if (decodedEnv is List) {
          envelope = List<double>.unmodifiable(
            decodedEnv.map((e) => (e as num).toDouble()),
          );
        }
      }
      final iUpdated =
          DateTime.tryParse(row['i_updated_at'] as String)?.toUtc() ??
          DateTime.now().toUtc();

      inrush = FixtureInrushTelemetry(
        supplyContext: FixtureInrushSupplyContext.fromJson(supplyMap),
        iPeakA: (row['i_peak_a'] as num).toDouble(),
        iRmsHalfCycleA: (row['i_rms_half_cycle_a'] as num).toDouble(),
        pulseWidthT50Ms: (row['i_pulse_width_t50_ms'] as num).toDouble(),
        i2t100msA2s: (row['i_i2t_100ms_a2s'] as num).toDouble(),
        envelope50msA: envelope,
        updatedAt: iUpdated,
      );
    }

    final createdAt =
        DateTime.tryParse(row['f_created_at'] as String)?.toUtc() ??
        DateTime.now().toUtc();
    final updatedAt =
        DateTime.tryParse(row['f_updated_at'] as String)?.toUtc() ??
        DateTime.now().toUtc();

    return FixturePowerRecord(
      id: row['f_id'] as String,
      manufacturer: row['f_manufacturer'] as String,
      model: row['f_model'] as String,
      mode: row['f_mode'] as String,
      category: row['f_category'] as String,
      voltageBand: voltageBand,
      nominalVoltageV: nominalV,
      nominalFrequencyHz: (row['f_nominal_frequency_hz'] as num).toDouble(),
      tags: List<String>.unmodifiable(tags),
      createdAt: createdAt,
      updatedAt: updatedAt,
      states: states,
      inrush: inrush,
    );
  }

  /// Schedules a coalesced in-process change notification on [onFixturesChanged].
  void notifyChanged() {
    _notifier.notify();
  }

  /// Stops the external change watcher, closes the SQLite connection, closes
  /// the notifier, and resets the cached [instance] singleton if applicable.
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
