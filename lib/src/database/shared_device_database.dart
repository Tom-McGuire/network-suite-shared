import 'dart:async';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../models/custom_device_category.dart';
import '../models/device_category.dart';
import '../models/shared_device.dart';
import '../models/unified_device_category.dart';
import '../oui/oui_lookup.dart';
import 'sqlite_helpers.dart';

/// Manages the cross-process SQLite database storing global device identity mappings.
///
/// Multi-process concurrency is achieved via SQLite Write-Ahead Logging (WAL mode),
/// a 5,000ms busy timeout, and `BEGIN IMMEDIATE` write transactions, allowing
/// simultaneous read/write operations across multiple Network Suite processes
/// without database lock errors.
class SharedDeviceDatabase {
  static SharedDeviceDatabase? _instance;
  static SharedDeviceDatabase get instance => _instance ??= SharedDeviceDatabase();

  /// Current SQLite `PRAGMA user_version` schema version.
  static const int currentSchemaVersion = 2;

  /// Interval at which file-backed databases poll for writes made by *other*
  /// processes (see [_startExternalChangeWatcher]).
  static const Duration externalChangePollInterval = Duration(seconds: 1);

  /// Default throttle window for coalescing rapid in-process change notifications.
  static const Duration defaultNotifyThrottleDuration = Duration(
    milliseconds: 100,
  );

  Database? _db;
  String? _databasePath;
  final CoalescedChangeNotifier _notifier;

  Timer? _externalChangeTimer;
  int? _lastDataVersion;

  SharedDeviceDatabase({
    Database? customDb,
    String? customPath,
    Duration? notifyThrottleDuration,
  }) : _notifier = CoalescedChangeNotifier(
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

  /// Absolute filesystem path to the current database file.
  String? get databasePath => _databasePath;

  /// Broadcast stream notifying listeners when devices are added, updated, or removed.
  ///
  /// Rapid bursts are coalesced per microtask and throttled so listeners
  /// reload efficiently rather than per row.
  Stream<void> get onDatabaseChanged => _notifier.stream;

  /// Resolves the canonical shared database directory based on the host operating system.
  static String getDefaultDirectoryPath() {
    if (Platform.isWindows) {
      final localAppData = Platform.environment['LOCALAPPDATA'] ??
          p.join(Platform.environment['USERPROFILE'] ?? 'C:', 'AppData', 'Local');
      return p.join(localAppData, 'NetworkSuite');
    } else if (Platform.isMacOS) {
      final home = Platform.environment['HOME'] ?? '';
      return p.join(home, 'Library', 'Application Support', 'NetworkSuite');
    } else {
      // Linux and other POSIX
      final xdg = Platform.environment['XDG_DATA_HOME'];
      if (xdg != null && xdg.isNotEmpty) {
        return p.join(xdg, 'NetworkSuite');
      }
      final home = Platform.environment['HOME'] ?? '';
      return p.join(home, '.local', 'share', 'NetworkSuite');
    }
  }

  /// Resolves the default shared database file path.
  static String getDefaultDatabasePath() {
    return p.join(getDefaultDirectoryPath(), 'shared_devices.db');
  }

  /// Initializes the SQLite database.
  ///
  /// If [dbPath] is provided, it uses that path; otherwise it falls back
  /// to the standard cross-platform NetworkSuite directory.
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

    _db = targetPath == ':memory:' ? sqlite3.openInMemory() : sqlite3.open(targetPath);
    _initSchema();
    if (targetPath != ':memory:') {
      _startExternalChangeWatcher();
    }
  }

  /// Polls SQLite's `PRAGMA data_version`, which only changes when a
  /// *different* connection (i.e. another Network Suite process) commits a
  /// write. Each change is surfaced through [onDatabaseChanged] so every
  /// running app refreshes live (e.g. when the suite theme is toggled).
  void _startExternalChangeWatcher() {
    _externalChangeTimer?.cancel();
    _lastDataVersion = _readDataVersion();
    _externalChangeTimer = Timer.periodic(externalChangePollInterval, (_) {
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

    // Set busy_timeout first so WAL negotiation and migrations wait cleanly
    // across concurrent suite app startups.
    try {
      db.execute('PRAGMA busy_timeout = 5000;');
      db.execute('PRAGMA journal_mode = WAL;');
      db.execute('PRAGMA synchronous = NORMAL;');
    } catch (_) {
      // In-memory or restricted environments may safely ignore WAL pragma errors
    }

    if (_readUserVersion(db) >= currentSchemaVersion) {
      return;
    }

    runImmediateWriteTransaction(db, () {
      // Re-check inside BEGIN IMMEDIATE so concurrent process startups never race.
      final version = _readUserVersion(db);
      if (version >= currentSchemaVersion) return;

      db.execute('''
        CREATE TABLE IF NOT EXISTS shared_devices (
          mac_address TEXT PRIMARY KEY NOT NULL,
          name TEXT NOT NULL,
          vendor TEXT,
          device_type TEXT,
          notes TEXT,
          source_app TEXT NOT NULL,
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL,
          is_igmp_querier INTEGER NOT NULL DEFAULT 0,
          last_querier_seen TEXT,
          igmp_querier_version TEXT,
          has_custom_name INTEGER NOT NULL DEFAULT 1
        );

        CREATE INDEX IF NOT EXISTS idx_shared_name ON shared_devices(name);
        CREATE INDEX IF NOT EXISTS idx_shared_vendor ON shared_devices(vendor);
        CREATE INDEX IF NOT EXISTS idx_shared_type ON shared_devices(device_type);

        CREATE TABLE IF NOT EXISTS custom_device_categories (
          id TEXT PRIMARY KEY NOT NULL,          -- Slug/key, e.g. "firewall", "smart_tv"
          label TEXT NOT NULL,                  -- Display name, e.g. "Firewall / UTM", "Smart TV"
          icon_name TEXT NOT NULL DEFAULT 'devices_other', -- Material icon identifier key
          color_hex TEXT,                       -- Optional accent color, e.g. "#FF5722"
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL
        );

        CREATE INDEX IF NOT EXISTS idx_custom_category_label ON custom_device_categories(label);

        CREATE TABLE IF NOT EXISTS suite_settings (
          key TEXT PRIMARY KEY NOT NULL,
          value TEXT NOT NULL,
          updated_at TEXT NOT NULL
        );
      ''');

      if (version < 1) {
        _migrateToV1(db);
      }
      if (version < 2) {
        _migrateToV2(db);
      }

      db.execute('PRAGMA user_version = $currentSchemaVersion;');
    });
  }

  void _migrateToV1(Database db) {
    final columns = _getSharedDevicesColumns(db);
    if (!columns.contains('is_igmp_querier')) {
      db.execute(
        'ALTER TABLE shared_devices ADD COLUMN is_igmp_querier INTEGER NOT NULL DEFAULT 0;',
      );
    }
    if (!columns.contains('last_querier_seen')) {
      db.execute(
        'ALTER TABLE shared_devices ADD COLUMN last_querier_seen TEXT;',
      );
    }
    if (!columns.contains('igmp_querier_version')) {
      db.execute(
        'ALTER TABLE shared_devices ADD COLUMN igmp_querier_version TEXT;',
      );
    }
    db.execute(
      'CREATE INDEX IF NOT EXISTS idx_shared_igmp_querier ON shared_devices(is_igmp_querier);',
    );
  }

  void _migrateToV2(Database db) {
    final columns = _getSharedDevicesColumns(db);
    if (!columns.contains('has_custom_name')) {
      db.execute(
        'ALTER TABLE shared_devices ADD COLUMN has_custom_name INTEGER NOT NULL DEFAULT 1;',
      );
    }

    // Normalize existing device_type casing so category filters match consistently.
    db.execute('''
      UPDATE shared_devices
      SET device_type = NULLIF(LOWER(TRIM(device_type)), '')
      WHERE device_type IS NOT NULL;
    ''');

    // Backfill has_custom_name for existing rows.
    final rows = db.select(
      'SELECT mac_address, name, has_custom_name FROM shared_devices;',
    );
    if (rows.isNotEmpty) {
      final stmt = db.prepare(
        'UPDATE shared_devices SET has_custom_name = ? WHERE mac_address = ?;',
      );
      try {
        for (final row in rows) {
          final mac = row['mac_address'] as String;
          final name = row['name'] as String;
          final expected = SharedDevice.isCustomName(name, mac) ? 1 : 0;
          if (row['has_custom_name'] != expected) {
            stmt.execute([expected, mac]);
          }
        }
      } finally {
        stmt.close();
      }
    }

    db.execute(
      'CREATE INDEX IF NOT EXISTS idx_shared_has_custom_name ON shared_devices(has_custom_name);',
    );
  }

  Set<String> _getSharedDevicesColumns(Database db) {
    return db
        .select('PRAGMA table_info(shared_devices)')
        .map((row) => row['name'] as String)
        .toSet();
  }

  static String? _normalizeDeviceType(String? raw) {
    if (raw == null) return null;
    final normalized = raw.trim().toLowerCase();
    return normalized.isEmpty ? null : normalized;
  }

  static String _escapeLike(String input) {
    return input
        .replaceAll(r'\', r'\\')
        .replaceAll('%', r'\%')
        .replaceAll('_', r'\_');
  }

  /// Settings key under which the suite-wide theme mode is stored.
  static const String themeModeKey = 'theme_mode';

  /// Returns the suite-wide theme mode: `'dark'` (default) or `'light'`.
  Future<String> getThemeMode() async {
    final db = _db;
    if (db == null) return 'dark';
    final rows = db.select(
      'SELECT value FROM suite_settings WHERE key = ? LIMIT 1;',
      [themeModeKey],
    );
    if (rows.isEmpty) return 'dark';
    return rows.first['value'] == 'light' ? 'light' : 'dark';
  }

  /// Sets the suite-wide theme mode (`'dark'` or `'light'`) and notifies
  /// listeners in this process; other processes pick it up via the
  /// external change watcher.
  Future<void> setThemeMode(String mode) async {
    if (mode != 'dark' && mode != 'light') {
      throw ArgumentError.value(mode, 'mode', "must be 'dark' or 'light'");
    }
    final db = _db;
    if (db == null) {
      throw StateError('SharedDeviceDatabase is not initialized.');
    }
    db.execute(
      'INSERT OR REPLACE INTO suite_settings (key, value, updated_at) VALUES (?, ?, ?);',
      [themeModeKey, mode, DateTime.now().toUtc().toIso8601String()],
    );
    notifyChanged();
  }

  /// Retrieves a device by its MAC address.
  /// Returns `null` if the MAC is not present in the database.
  SharedDevice? getDeviceByMac(String mac) {
    final db = _db;
    if (db == null) return null;

    final normalized = SharedDevice.normalizeMac(mac);
    final rows = db.select(
      'SELECT * FROM shared_devices WHERE mac_address = ? LIMIT 1',
      [normalized],
    );

    if (rows.isEmpty) return null;
    return _rowToDevice(rows.first);
  }

  /// Retrieves all registered devices, with optional search query, category filtering,
  /// and option to hide devices that only have default MAC address labels.
  List<SharedDevice> getAllDevices({
    String? query,
    String? deviceType,
    String sortBy = 'updated_at',
    bool ascending = false,
    bool hideDefaultNamed = false,
    bool onlyIgmpQueriers = false,
  }) {
    final db = _db;
    if (db == null) return [];

    final conditions = <String>[];
    final params = <dynamic>[];

    if (query != null && query.trim().isNotEmpty) {
      final cleanQuery = '%${_escapeLike(query.trim().toLowerCase())}%';
      conditions.add(
        "(LOWER(name) LIKE ? ESCAPE '\\' "
        "OR LOWER(mac_address) LIKE ? ESCAPE '\\' "
        "OR LOWER(vendor) LIKE ? ESCAPE '\\' "
        "OR LOWER(notes) LIKE ? ESCAPE '\\')",
      );
      params.addAll([cleanQuery, cleanQuery, cleanQuery, cleanQuery]);
    }

    final normalizedType = _normalizeDeviceType(deviceType);
    if (normalizedType != null && normalizedType != 'all') {
      conditions.add('device_type = ?');
      params.add(normalizedType);
    }

    if (hideDefaultNamed) {
      conditions.add('has_custom_name = 1');
    }

    if (onlyIgmpQueriers) {
      conditions.add('is_igmp_querier = 1');
    }

    final whereClause = conditions.isNotEmpty ? 'WHERE ${conditions.join(' AND ')}' : '';
    final order = ascending ? 'ASC' : 'DESC';

    // Whitelist sort column to prevent SQL injection
    final validColumns = {
      'name': 'name',
      'mac': 'mac_address',
      'vendor': 'vendor',
      'type': 'device_type',
      'created_at': 'created_at',
      'updated_at': 'updated_at',
    };
    final sortCol = validColumns[sortBy] ?? 'updated_at';

    final rows = db.select(
      'SELECT * FROM shared_devices $whereClause ORDER BY $sortCol $order',
      params,
    );

    return rows.map(_rowToDevice).toList();
  }

  /// Inserts or updates a device record.
  ///
  /// Devices with an invalid MAC address are silently ignored (matching
  /// [markIgmpQuerier]).
  void upsertDevice(SharedDevice device) {
    final db = _db;
    if (db == null) return;

    if (_upsertDeviceNoNotify(db, device)) {
      notifyChanged();
    }
  }

  bool _upsertDeviceNoNotify(Database db, SharedDevice device) {
    final normalizedMac = SharedDevice.normalizeMac(device.macAddress);
    if (!SharedDevice.isValidMac(normalizedMac)) return false;

    final cleanName = device.name.trim();
    final now = DateTime.now().toUtc().toIso8601String();
    final hasCustomName = SharedDevice.isCustomName(cleanName, normalizedMac)
        ? 1
        : 0;

    db.execute('''
      INSERT INTO shared_devices (
        mac_address, name, vendor, device_type, notes, source_app, created_at, updated_at,
        is_igmp_querier, last_querier_seen, igmp_querier_version, has_custom_name
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(mac_address) DO UPDATE SET
        name = excluded.name,
        vendor = COALESCE(excluded.vendor, shared_devices.vendor),
        device_type = COALESCE(excluded.device_type, shared_devices.device_type),
        notes = COALESCE(excluded.notes, shared_devices.notes),
        source_app = excluded.source_app,
        updated_at = excluded.updated_at,
        is_igmp_querier = CASE
          WHEN excluded.is_igmp_querier = 1 THEN 1
          ELSE shared_devices.is_igmp_querier
        END,
        last_querier_seen = COALESCE(excluded.last_querier_seen, shared_devices.last_querier_seen),
        igmp_querier_version = COALESCE(excluded.igmp_querier_version, shared_devices.igmp_querier_version),
        has_custom_name = excluded.has_custom_name
    ''', [
      normalizedMac,
      cleanName,
      device.vendor?.trim(),
      _normalizeDeviceType(device.deviceType),
      device.notes?.trim(),
      device.sourceApp.trim(),
      device.createdAt.toUtc().toIso8601String(),
      now,
      device.isIgmpQuerier ? 1 : 0,
      device.lastQuerierSeen?.toUtc().toIso8601String(),
      device.igmpQuerierVersion?.trim(),
      hasCustomName,
    ]);

    return true;
  }

  /// Updates only the friendly name of a device identified by its MAC address.
  /// If the device does not exist, no action is taken.
  void updateDeviceName(String mac, String newName) {
    final db = _db;
    if (db == null) return;

    final normalizedMac = SharedDevice.normalizeMac(mac);
    final cleanName = newName.trim();
    final now = DateTime.now().toUtc().toIso8601String();
    final hasCustomName = SharedDevice.isCustomName(cleanName, normalizedMac)
        ? 1
        : 0;

    db.execute('''
      UPDATE shared_devices 
      SET name = ?, has_custom_name = ?, updated_at = ?
      WHERE mac_address = ?
    ''', [cleanName, hasCustomName, now, normalizedMac]);

    notifyChanged();
  }

  /// Deletes a device from the database by MAC address.
  void deleteDevice(String mac) {
    final db = _db;
    if (db == null) return;

    final normalizedMac = SharedDevice.normalizeMac(mac);
    db.execute('DELETE FROM shared_devices WHERE mac_address = ?', [normalizedMac]);

    notifyChanged();
  }

  /// Updates device metadata (name, category/device_type, vendor, notes, IGMP querier)
  /// for a device identified by its MAC address.
  ///
  /// Any parameter left `null` will keep its existing value unchanged.
  void updateDeviceDetails(
    String mac, {
    String? name,
    String? deviceType,
    String? vendor,
    String? notes,
    bool? isIgmpQuerier,
    DateTime? lastQuerierSeen,
    String? igmpQuerierVersion,
  }) {
    final db = _db;
    if (db == null) return;

    final normalizedMac = SharedDevice.normalizeMac(mac);
    final now = DateTime.now().toUtc().toIso8601String();

    final updates = <String>['updated_at = ?'];
    final params = <dynamic>[now];

    if (name != null) {
      final cleanName = name.trim();
      updates.add('name = ?');
      params.add(cleanName);
      updates.add('has_custom_name = ?');
      params.add(SharedDevice.isCustomName(cleanName, normalizedMac) ? 1 : 0);
    }
    if (deviceType != null) {
      updates.add('device_type = ?');
      params.add(_normalizeDeviceType(deviceType));
    }
    if (vendor != null) {
      updates.add('vendor = ?');
      params.add(vendor.trim());
    }
    if (notes != null) {
      updates.add('notes = ?');
      params.add(notes.trim());
    }
    if (isIgmpQuerier != null) {
      updates.add('is_igmp_querier = ?');
      params.add(isIgmpQuerier ? 1 : 0);
    }
    if (lastQuerierSeen != null) {
      updates.add('last_querier_seen = ?');
      params.add(lastQuerierSeen.toUtc().toIso8601String());
    }
    if (igmpQuerierVersion != null) {
      updates.add('igmp_querier_version = ?');
      params.add(igmpQuerierVersion.trim());
    }

    params.add(normalizedMac);

    db.execute('''
      UPDATE shared_devices
      SET ${updates.join(', ')}
      WHERE mac_address = ?
    ''', params);

    notifyChanged();
  }

  /// Flags [mac] as an active IGMP Querier in `shared_devices`, preserving any
  /// existing custom name/notes or creating a switch entry if unknown.
  ///
  /// When [exclusive] is `true`, clears `is_igmp_querier` on all other rows
  /// inside the same atomic transaction.
  void markIgmpQuerier(
    String mac, {
    DateTime? seenAt,
    String? igmpVersion,
    String? name,
    String? vendor,
    String sourceApp = 'igmp-tester',
    bool exclusive = false,
  }) {
    final db = _db;
    if (db == null) return;

    final normalizedMac = SharedDevice.normalizeMac(mac);
    if (!SharedDevice.isValidMac(normalizedMac)) return;

    final seen = (seenAt ?? DateTime.now()).toUtc();
    final seenIso = seen.toIso8601String();
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final rawVersion = igmpVersion?.trim();
    final cleanVersion =
        (rawVersion != null && rawVersion.isNotEmpty) ? rawVersion : null;

    runImmediateWriteTransaction(db, () {
      if (exclusive) {
        db.execute(
          'UPDATE shared_devices SET is_igmp_querier = 0, updated_at = ? WHERE mac_address != ? AND is_igmp_querier = 1',
          [nowIso, normalizedMac],
        );
      }

      final existing = getDeviceByMac(normalizedMac);
      if (existing != null) {
        db.execute('''
          UPDATE shared_devices
          SET is_igmp_querier = 1,
              last_querier_seen = ?,
              igmp_querier_version = COALESCE(?, igmp_querier_version),
              updated_at = ?
          WHERE mac_address = ?
        ''', [seenIso, cleanVersion, nowIso, normalizedMac]);
      } else {
        final trimmedVendor = vendor?.trim();
        final resolvedVendor =
            (trimmedVendor != null && trimmedVendor.isNotEmpty)
                ? trimmedVendor
                : OuiLookup.lookupVendorOrNull(normalizedMac);
        final resolvedName = (name != null && name.trim().isNotEmpty)
            ? name.trim()
            : 'IGMP Querier ($normalizedMac)';
        final hasCustomName =
            SharedDevice.isCustomName(resolvedName, normalizedMac) ? 1 : 0;

        db.execute('''
          INSERT INTO shared_devices (
            mac_address, name, vendor, device_type, notes, source_app,
            created_at, updated_at, is_igmp_querier, last_querier_seen,
            igmp_querier_version, has_custom_name
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 1, ?, ?, ?)
        ''', [
          normalizedMac,
          resolvedName,
          resolvedVendor,
          DeviceCategory.switchDevice.key,
          null,
          sourceApp.trim(),
          nowIso,
          nowIso,
          seenIso,
          cleanVersion,
          hasCustomName,
        ]);
      }
    });

    notifyChanged();
  }

  /// Clears the `is_igmp_querier` flag for [mac].
  void clearIgmpQuerier(String mac, {bool clearLastSeen = false}) {
    final db = _db;
    if (db == null) return;

    final normalizedMac = SharedDevice.normalizeMac(mac);
    final nowIso = DateTime.now().toUtc().toIso8601String();

    if (clearLastSeen) {
      db.execute('''
        UPDATE shared_devices
        SET is_igmp_querier = 0,
            last_querier_seen = NULL,
            igmp_querier_version = NULL,
            updated_at = ?
        WHERE mac_address = ?
      ''', [nowIso, normalizedMac]);
    } else {
      db.execute('''
        UPDATE shared_devices
        SET is_igmp_querier = 0,
            updated_at = ?
        WHERE mac_address = ?
      ''', [nowIso, normalizedMac]);
    }

    notifyChanged();
  }

  /// Retrieves devices flagged as IGMP Queriers, ordered by most recently seen.
  ///
  /// When [activeWithin] is supplied, filters to queriers whose
  /// `lastQuerierSeen` timestamp falls within that window from UTC now.
  List<SharedDevice> getIgmpQueriers({Duration? activeWithin}) {
    final db = _db;
    if (db == null) return [];

    final rows = db.select('''
      SELECT * FROM shared_devices
      WHERE is_igmp_querier = 1
      ORDER BY last_querier_seen DESC, updated_at DESC
    ''');

    final queriers = rows.map(_rowToDevice);
    if (activeWithin != null) {
      final nowUtc = DateTime.now().toUtc();
      return queriers
          .where(
            (d) =>
                d.lastQuerierSeen != null &&
                nowUtc.difference(d.lastQuerierSeen!.toUtc()) <= activeWithin,
          )
          .toList();
    }
    return queriers.toList();
  }

  /// Retrieves all user-defined custom categories ordered alphabetically by label.
  List<CustomDeviceCategory> getCustomCategories() {
    final db = _db;
    if (db == null) return [];

    final rows = db.select(
      'SELECT * FROM custom_device_categories ORDER BY label ASC',
    );

    return rows.map((row) => CustomDeviceCategory.fromMap(row)).toList();
  }

  /// Retrieves a single custom category by its [id] slug, or `null` if not found.
  CustomDeviceCategory? getCustomCategoryById(String id) {
    final db = _db;
    if (db == null) return null;

    final rows = db.select(
      'SELECT * FROM custom_device_categories WHERE id = ? LIMIT 1',
      [id.trim().toLowerCase()],
    );

    if (rows.isEmpty) return null;
    return CustomDeviceCategory.fromMap(rows.first);
  }

  /// Inserts or replaces a user-defined custom category.
  void upsertCustomCategory(CustomDeviceCategory category) {
    final db = _db;
    if (db == null) return;

    final now = DateTime.now().toUtc().toIso8601String();
    db.execute('''
      INSERT INTO custom_device_categories (
        id, label, icon_name, color_hex, created_at, updated_at
      ) VALUES (?, ?, ?, ?, ?, ?)
      ON CONFLICT(id) DO UPDATE SET
        label = excluded.label,
        icon_name = excluded.icon_name,
        color_hex = excluded.color_hex,
        updated_at = excluded.updated_at
    ''', [
      category.id.trim().toLowerCase(),
      category.label.trim(),
      category.iconName.trim(),
      category.colorHex?.trim(),
      category.createdAt.toUtc().toIso8601String(),
      now,
    ]);

    notifyChanged();
  }

  /// Deletes a user-defined custom category by [id], updates any devices
  /// assigned to this category to have `device_type = 'other'`, and fires `notifyChanged()`.
  void deleteCustomCategory(String id) {
    final db = _db;
    if (db == null) return;

    final cleanId = id.trim().toLowerCase();
    final now = DateTime.now().toUtc().toIso8601String();

    runImmediateWriteTransaction(db, () {
      db.execute(
        'DELETE FROM custom_device_categories WHERE id = ?',
        [cleanId],
      );
      db.execute(
        'UPDATE shared_devices SET device_type = ?, updated_at = ? WHERE LOWER(device_type) = ?',
        ['other', now, cleanId],
      );
    });

    notifyChanged();
  }

  /// Resolves the unified list of categories combining built-ins and custom categories.
  List<UnifiedDeviceCategory> getUnifiedCategories() {
    return UnifiedDeviceCategory.getAll(customCategories: getCustomCategories());
  }

  /// Returns the total count of registered devices.
  int getDeviceCount() {
    final db = _db;
    if (db == null) return 0;

    final result = db.select('SELECT COUNT(*) AS count FROM shared_devices');
    return (result.first['count'] as int?) ?? 0;
  }

  /// Imports a batch of devices inside a single `BEGIN IMMEDIATE` transaction
  /// and emits at most one change notification after commit.
  ///
  /// Devices with invalid MAC addresses are skipped.
  void importBatch(List<SharedDevice> devices) {
    final db = _db;
    if (db == null || devices.isEmpty) return;

    var wroteAny = false;
    runImmediateWriteTransaction(db, () {
      for (final device in devices) {
        if (_upsertDeviceNoNotify(db, device)) {
          wroteAny = true;
        }
      }
    });

    if (wroteAny) {
      notifyChanged();
    }
  }

  /// Schedules a coalesced in-process change notification on [onDatabaseChanged].
  void notifyChanged() {
    _notifier.notify();
  }

  SharedDevice _rowToDevice(Row row) {
    final rawQuerier = row['is_igmp_querier'];
    final parsedQuerier = rawQuerier is bool
        ? rawQuerier
        : (rawQuerier is num ? rawQuerier != 0 : false);
    final rawLastQuerier = row['last_querier_seen'] as String?;

    return SharedDevice(
      macAddress: row['mac_address'] as String,
      name: row['name'] as String,
      vendor: row['vendor'] as String?,
      deviceType: _normalizeDeviceType(row['device_type'] as String?),
      notes: row['notes'] as String?,
      sourceApp: row['source_app'] as String,
      createdAt:
          DateTime.tryParse(row['created_at'] as String) ??
          DateTime.now().toUtc(),
      updatedAt:
          DateTime.tryParse(row['updated_at'] as String) ??
          DateTime.now().toUtc(),
      isIgmpQuerier: parsedQuerier,
      lastQuerierSeen:
          rawLastQuerier != null ? DateTime.tryParse(rawLastQuerier) : null,
      igmpQuerierVersion: row['igmp_querier_version'] as String?,
    );
  }

  /// Closes the database connection and releases timers/streams.
  ///
  /// If this is the cached [instance] singleton, resets it so a subsequent
  /// access creates a fresh instance. Re-calling [init] on this instance also
  /// recreates the change stream cleanly.
  void close() {
    _externalChangeTimer?.cancel();
    _externalChangeTimer = null;
    _db?.close();
    _db = null;
    _notifier.close();
    if (identical(_instance, this)) {
      _instance = null;
    }
  }
}
