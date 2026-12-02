import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:network_suite_shared/network_suite_shared.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  group('SharedDevice model & MAC Normalization', () {
    test('normalizes various raw MAC address formats correctly', () {
      const canonical = '00:1A:2B:3C:4D:5E';

      expect(SharedDevice.normalizeMac('001A2B3C4D5E'), canonical);
      expect(SharedDevice.normalizeMac('00-1A-2B-3C-4D-5E'), canonical);
      expect(SharedDevice.normalizeMac('00:1a:2b:3c:4d:5e'), canonical);
      expect(SharedDevice.normalizeMac('001a.2b3c.4d5e'), canonical);
      expect(SharedDevice.normalizeMac('  00 1a 2b 3c 4d 5e  '), canonical);
    });

    test('validates 6-byte MAC addresses', () {
      expect(SharedDevice.isValidMac('00:1A:2B:3C:4D:5E'), isTrue);
      expect(SharedDevice.isValidMac('001122334455'), isTrue);
      expect(SharedDevice.isValidMac('000000000000'), isFalse);
      expect(SharedDevice.isValidMac('192.168.1.1'), isFalse);
      expect(SharedDevice.isValidMac('not_a_mac'), isFalse);
    });

    test('extracts 3-byte OUI prefix', () {
      final device = SharedDevice(
        macAddress: '00:1A:2B:3C:4D:5E',
        name: 'Test Device',
        sourceApp: 'unit_test',
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      );

      expect(device.ouiPrefix, '001A2B');
    });
  });

  group('OuiLookup Service', () {
    test('resolves known vendors and multicast/virtual addresses', () {
      expect(OuiLookup.lookupVendor('00:00:0C:11:22:33'), 'Cisco Systems, Inc.');
      expect(OuiLookup.lookupVendor('F0:18:98:AA:BB:CC'), 'Apple, Inc.');
      expect(OuiLookup.lookupVendor('B8:27:EB:01:02:03'), 'Raspberry Pi Foundation');
      expect(OuiLookup.lookupVendor('01:00:5E:00:00:01'), 'IPv4 Multicast (IANA)');
    });

    test('infers category from vendor/name', () {
      expect(OuiLookup.inferCategory('Cisco Systems', 'Core Switch'), DeviceCategory.switchDevice);
      expect(OuiLookup.inferCategory('MikroTik', 'Main Gateway'), DeviceCategory.router);
      expect(OuiLookup.inferCategory('Synology Incorporated', 'DiskStation'), DeviceCategory.nas);
      expect(OuiLookup.inferCategory('HP Inc.', 'Office LaserJet'), DeviceCategory.printer);
      expect(OuiLookup.inferCategory('Apple, Inc.', "Tom's iPhone"), DeviceCategory.mobile);
    });
  });

  group('SharedDeviceDatabase CRUD & Name Updates', () {
    late SharedDeviceDatabase db;

    setUp(() async {
      db = SharedDeviceDatabase();
      await db.init(dbPath: ':memory:');
    });

    tearDown(() {
      db.close();
    });

    test('inserts and retrieves a device by MAC', () {
      final now = DateTime.now();
      final device = SharedDevice(
        macAddress: 'aa:bb:cc:dd:ee:ff',
        name: 'Office Switch',
        vendor: 'Cisco Systems, Inc.',
        deviceType: 'switch',
        notes: 'Rack 2, Port 24',
        sourceApp: 'arp-scout',
        createdAt: now,
        updatedAt: now,
      );

      db.upsertDevice(device);

      final retrieved = db.getDeviceByMac('AA-BB-CC-DD-EE-FF');
      expect(retrieved, isNotNull);
      expect(retrieved!.macAddress, 'AA:BB:CC:DD:EE:FF');
      expect(retrieved.name, 'Office Switch');
      expect(retrieved.vendor, 'Cisco Systems, Inc.');
      expect(retrieved.deviceType, 'switch');
      expect(retrieved.notes, 'Rack 2, Port 24');
      expect(retrieved.sourceApp, 'arp-scout');
    });

    test('updates device name at any point while keeping other data intact', () {
      final now = DateTime.now();
      final device = SharedDevice(
        macAddress: '00:11:22:33:44:55',
        name: 'Initial Name',
        vendor: 'Apple, Inc.',
        deviceType: 'pc',
        sourceApp: 'launcher',
        createdAt: now,
        updatedAt: now,
      );

      db.upsertDevice(device);

      // Verify initial state
      var retrieved = db.getDeviceByMac('00:11:22:33:44:55');
      expect(retrieved!.name, 'Initial Name');

      // Update name to a custom label
      db.updateDeviceName('00:11:22:33:44:55', "Tom's MacBook Pro");

      retrieved = db.getDeviceByMac('00:11:22:33:44:55');
      expect(retrieved!.name, "Tom's MacBook Pro");
      expect(retrieved.vendor, 'Apple, Inc.'); // Vendor retained
      expect(retrieved.deviceType, 'pc');      // Category retained
    });

    test('deletes device by MAC', () {
      final now = DateTime.now();
      db.upsertDevice(SharedDevice(
        macAddress: '11:22:33:44:55:66',
        name: 'Temporary Device',
        sourceApp: 'test',
        createdAt: now,
        updatedAt: now,
      ));

      expect(db.getDeviceCount(), 1);
      db.deleteDevice('11:22:33:44:55:66');
      expect(db.getDeviceCount(), 0);
      expect(db.getDeviceByMac('11:22:33:44:55:66'), isNull);
    });

    test('queries devices with search and filters', () {
      final now = DateTime.now();
      db.upsertDevice(SharedDevice(
        macAddress: '11:11:11:11:11:11',
        name: 'Gateway Router',
        vendor: 'MikroTik',
        deviceType: 'router',
        sourceApp: 'test',
        createdAt: now,
        updatedAt: now,
      ));

      db.upsertDevice(SharedDevice(
        macAddress: '22:22:22:22:22:22',
        name: 'Database Server',
        vendor: 'Dell Inc.',
        deviceType: 'server',
        sourceApp: 'test',
        createdAt: now,
        updatedAt: now,
      ));

      // Filter by type
      final routers = db.getAllDevices(deviceType: 'router');
      expect(routers.length, 1);
      expect(routers.first.name, 'Gateway Router');

      // Search by query
      final queryResults = db.getAllDevices(query: 'Dell');
      expect(queryResults.length, 1);
      expect(queryResults.first.name, 'Database Server');
    });

    test('updateDeviceDetails updates selected metadata fields and triggers notification', () async {
      final now = DateTime.now();
      var notificationCount = 0;
      final sub = db.onDatabaseChanged.listen((_) => notificationCount++);

      db.upsertDevice(SharedDevice(
        macAddress: '33:33:33:33:33:33',
        name: 'Initial Name',
        vendor: 'Old Vendor',
        deviceType: 'pc',
        notes: 'Initial notes',
        sourceApp: 'test',
        createdAt: now,
        updatedAt: now,
      ));

      // Partial update: only name and deviceType
      db.updateDeviceDetails(
        '33:33:33:33:33:33',
        name: 'Updated Name',
        deviceType: 'server',
      );

      final updated = db.getDeviceByMac('33:33:33:33:33:33')!;
      expect(updated.name, 'Updated Name');
      expect(updated.deviceType, 'server');
      expect(updated.vendor, 'Old Vendor'); // Unchanged
      expect(updated.notes, 'Initial notes'); // Unchanged

      // Partial update: notes and vendor
      db.updateDeviceDetails(
        '33:33:33:33:33:33',
        vendor: 'New Vendor',
        notes: 'New notes',
      );

      final updated2 = db.getDeviceByMac('33:33:33:33:33:33')!;
      expect(updated2.name, 'Updated Name');
      expect(updated2.vendor, 'New Vendor');
      expect(updated2.notes, 'New notes');

      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect(notificationCount, 1); // Coalesced synchronous burst
    });

    test('hideDefaultNamed filters out auto-generated or raw MAC placeholders', () {
      final now = DateTime.now();
      db.upsertDevice(SharedDevice(
        macAddress: '11:11:11:11:11:11',
        name: 'Device 11:11:11:11:11:11',
        sourceApp: 'test',
        createdAt: now,
        updatedAt: now,
      ));
      db.upsertDevice(SharedDevice(
        macAddress: '22:22:22:22:22:22',
        name: 'Living Room TV',
        sourceApp: 'test',
        createdAt: now,
        updatedAt: now,
      ));

      expect(db.getAllDevices().length, 2);
      final customOnly = db.getAllDevices(hideDefaultNamed: true);
      expect(customOnly.length, 1);
      expect(customOnly.first.name, 'Living Room TV');
    });
  });

  group('CustomDeviceCategory & UnifiedDeviceCategory', () {
    late SharedDeviceDatabase db;

    setUp(() async {
      db = SharedDeviceDatabase();
      await db.init(dbPath: ':memory:');
    });

    tearDown(() {
      db.close();
    });

    test('CustomDeviceCategory model serialization and icon/color resolution', () {
      final now = DateTime.now();
      final category = CustomDeviceCategory(
        id: 'smart_tv',
        label: 'Smart TV',
        iconName: 'tv',
        colorHex: '#FF5722',
        createdAt: now,
        updatedAt: now,
      );

      expect(category.icon, isNotNull);
      expect(category.color, isNotNull);
      expect(category.color!.toARGB32(), 0xFFFF5722);

      final map = category.toMap();
      final fromMap = CustomDeviceCategory.fromMap(map);
      expect(fromMap.id, 'smart_tv');
      expect(fromMap.label, 'Smart TV');
      expect(fromMap.iconName, 'tv');
      expect(fromMap.colorHex, '#FF5722');
    });

    test('UnifiedDeviceCategory merges built-ins and custom categories', () {
      final now = DateTime.now();
      final custom1 = CustomDeviceCategory(
        id: 'firewall',
        label: 'Firewall / UTM',
        iconName: 'security',
        createdAt: now,
        updatedAt: now,
      );

      final unifiedList = UnifiedDeviceCategory.getAll(customCategories: [custom1]);
      expect(unifiedList.any((c) => c.key == 'firewall' && c.isCustom), isTrue);
      expect(unifiedList.any((c) => c.key == 'pc' && !c.isCustom), isTrue);
      expect(unifiedList.last.key, 'other'); // 'other' placed at the end

      // Resolve custom
      final resolvedCustom = UnifiedDeviceCategory.resolve('firewall', customCategories: [custom1]);
      expect(resolvedCustom.label, 'Firewall / UTM');
      expect(resolvedCustom.isCustom, isTrue);

      // Resolve built-in
      final resolvedBuiltIn = UnifiedDeviceCategory.resolve('router');
      expect(resolvedBuiltIn.key, 'router');
      expect(resolvedBuiltIn.isCustom, isFalse);

      // Resolve unknown
      final resolvedUnknown = UnifiedDeviceCategory.resolve('unknown_device');
      expect(resolvedUnknown.key, 'unknown_device');
      expect(resolvedUnknown.isCustom, isTrue);
    });

    test('upsertCustomCategory, getCustomCategories, and deleteCustomCategory with fallback to other', () async {
      final now = DateTime.now();
      var notificationCount = 0;
      final sub = db.onDatabaseChanged.listen((_) => notificationCount++);

      // Initially empty
      expect(db.getCustomCategories(), isEmpty);

      // Upsert custom categories
      db.upsertCustomCategory(CustomDeviceCategory(
        id: 'firewall',
        label: 'Firewall / UTM',
        iconName: 'security',
        colorHex: '#E91E63',
        createdAt: now,
        updatedAt: now,
      ));

      db.upsertCustomCategory(CustomDeviceCategory(
        id: 'smart_tv',
        label: 'Smart TV',
        iconName: 'tv',
        colorHex: '#2196F3',
        createdAt: now,
        updatedAt: now,
      ));

      final categories = db.getCustomCategories();
      expect(categories.length, 2);
      expect(categories[0].id, 'firewall');
      expect(categories[1].id, 'smart_tv');

      // Assign device to custom category
      db.upsertDevice(SharedDevice(
        macAddress: '44:44:44:44:44:44',
        name: 'Edge Firewall',
        deviceType: 'firewall',
        sourceApp: 'test',
        createdAt: now,
        updatedAt: now,
      ));

      expect(db.getDeviceByMac('44:44:44:44:44:44')!.deviceType, 'firewall');

      // Delete custom category
      db.deleteCustomCategory('firewall');

      expect(db.getCustomCategories().length, 1);
      expect(db.getCustomCategoryById('firewall'), isNull);
      expect(db.getCustomCategoryById('smart_tv'), isNotNull);

      // Verify associated device migrated to 'other'
      final migratedDevice = db.getDeviceByMac('44:44:44:44:44:44')!;
      expect(migratedDevice.deviceType, 'other');

      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect(notificationCount, 1); // Coalesced synchronous burst
    });
  });

  group('SharedDeviceDatabase Advanced Operations & Utilities', () {
    test('getDefaultDirectoryPath and getDefaultDatabasePath return valid non-empty paths', () {
      final dir = SharedDeviceDatabase.getDefaultDirectoryPath();
      final dbPath = SharedDeviceDatabase.getDefaultDatabasePath();

      expect(dir, isNotEmpty);
      expect(dbPath, isNotEmpty);
      expect(dbPath, contains('shared_devices.db'));
    });

    test('lifecycle: isInitialized, databasePath, close, and getDeviceCount', () async {
      final db = SharedDeviceDatabase();
      expect(db.isInitialized, isFalse);
      expect(db.databasePath, isNull);
      expect(db.getDeviceCount(), 0);

      await db.init(dbPath: ':memory:');
      expect(db.isInitialized, isTrue);
      expect(db.databasePath, ':memory:');
      expect(db.getDeviceCount(), 0);

      final now = DateTime.now();
      db.upsertDevice(SharedDevice(
        macAddress: '11:22:33:44:55:66',
        name: 'Node 1',
        sourceApp: 'test',
        createdAt: now,
        updatedAt: now,
      ));
      expect(db.getDeviceCount(), 1);

      db.close();
      expect(db.isInitialized, isFalse);
    });

    test('importBatch imports multiple devices in an atomic transaction', () async {
      final db = SharedDeviceDatabase();
      await db.init(dbPath: ':memory:');

      final now = DateTime.now();
      final batch = [
        SharedDevice(
          macAddress: 'AA:11:11:11:11:11',
          name: 'Device A',
          sourceApp: 'batch_test',
          createdAt: now,
          updatedAt: now,
        ),
        SharedDevice(
          macAddress: 'BB:22:22:22:22:22',
          name: 'Device B',
          sourceApp: 'batch_test',
          createdAt: now,
          updatedAt: now,
        ),
      ];

      db.importBatch(batch);
      expect(db.getDeviceCount(), 2);
      expect(db.getDeviceByMac('AA:11:11:11:11:11'), isNotNull);
      expect(db.getDeviceByMac('BB:22:22:22:22:22'), isNotNull);

      // Empty batch does nothing
      db.importBatch([]);
      expect(db.getDeviceCount(), 2);

      db.close();
    });

    test('getUnifiedCategories returns combined built-in and custom list', () async {
      final db = SharedDeviceDatabase();
      await db.init(dbPath: ':memory:');

      final now = DateTime.now();
      db.upsertCustomCategory(CustomDeviceCategory(
        id: 'firewall',
        label: 'Firewall',
        createdAt: now,
        updatedAt: now,
      ));

      final unified = db.getUnifiedCategories();
      expect(unified.any((c) => c.key == 'firewall' && c.isCustom), isTrue);
      expect(unified.any((c) => c.key == 'router' && !c.isCustom), isTrue);
      expect(unified.last.key, 'other');

      db.close();
    });

    test('queries devices with all whitelisted sort columns and sort orders', () async {
      final db = SharedDeviceDatabase();
      await db.init(dbPath: ':memory:');

      final t1 = DateTime.parse('2026-10-01T10:00:00.000Z');
      final t2 = DateTime.parse('2026-10-02T10:00:00.000Z');

      db.upsertDevice(SharedDevice(
        macAddress: '00:00:00:00:00:01',
        name: 'Alpha Device',
        vendor: 'Apple',
        deviceType: 'pc',
        sourceApp: 'test',
        createdAt: t1,
        updatedAt: t1,
      ));

      db.upsertDevice(SharedDevice(
        macAddress: '00:00:00:00:00:02',
        name: 'Beta Device',
        vendor: 'Cisco',
        deviceType: 'router',
        sourceApp: 'test',
        createdAt: t2,
        updatedAt: t2,
      ));

      for (final col in ['name', 'mac', 'vendor', 'type', 'created_at', 'updated_at', 'unknown_fallback']) {
        final asc = db.getAllDevices(sortBy: col, ascending: true);
        final desc = db.getAllDevices(sortBy: col, ascending: false);
        expect(asc.length, 2);
        expect(desc.length, 2);
      }

      db.close();
    });

    test('updateDeviceDetails updates nothing when device is missing', () async {
      final db = SharedDeviceDatabase();
      await db.init(dbPath: ':memory:');

      // Does not throw when MAC not found
      expect(
        () => db.updateDeviceDetails('99:99:99:99:99:99', name: 'Nonexistent'),
        returnsNormally,
      );

      db.close();
    });

    test('database can be initialized with customPath', () {
      final db = SharedDeviceDatabase(customPath: ':memory:');
      expect(db.databasePath, ':memory:');
    });

    test('SharedDeviceDatabase.instance returns working singleton', () async {
      final instance = SharedDeviceDatabase.instance;
      expect(instance, isNotNull);
      expect(SharedDeviceDatabase.instance, same(instance));
    });

    test('database can be initialized with customDb', () {
      final inMemorySqlite = sqlite3.openInMemory();
      final db = SharedDeviceDatabase(customDb: inMemorySqlite);
      expect(db.isInitialized, isTrue);
      expect(db.getDeviceCount(), 0);
      db.close();
    });

    test('initializes database on disk creating parent directories', () async {
      final tempDir = Directory.systemTemp.createTempSync('ns_db_test_');
      final dbFilePath = p.join(tempDir.path, 'nested', 'test_shared.db');

      final db = SharedDeviceDatabase();
      await db.init(dbPath: dbFilePath);

      expect(db.isInitialized, isTrue);
      expect(File(dbFilePath).existsSync(), isTrue);

      db.close();
      tempDir.deleteSync(recursive: true);
    });
  });

  group('IGMP Querier Metadata & Legacy Migration', () {
    test('migrates legacy shared_devices schema without losing existing rows', () {
      final legacySqlite = sqlite3.openInMemory();
      legacySqlite.execute('''
        CREATE TABLE shared_devices (
          mac_address TEXT PRIMARY KEY NOT NULL,
          name TEXT NOT NULL,
          vendor TEXT,
          device_type TEXT,
          notes TEXT,
          source_app TEXT NOT NULL,
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL
        );
      ''');

      final nowIso = DateTime.now().toIso8601String();
      legacySqlite.execute('''
        INSERT INTO shared_devices (
          mac_address, name, vendor, device_type, notes, source_app, created_at, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
      ''', [
        '00:11:22:33:44:55',
        'Legacy Core Router',
        'Cisco Systems, Inc.',
        'router',
        'Legacy note',
        'arp-scout',
        nowIso,
        nowIso,
      ]);

      final db = SharedDeviceDatabase(customDb: legacySqlite);

      // Verify columns added via PRAGMA table_info
      final columns = legacySqlite
          .select('PRAGMA table_info(shared_devices)')
          .map((row) => row['name'] as String)
          .toSet();
      expect(
        columns,
        containsAll([
          'is_igmp_querier',
          'last_querier_seen',
          'igmp_querier_version',
        ]),
      );

      final legacyDevice = db.getDeviceByMac('00:11:22:33:44:55');
      expect(legacyDevice, isNotNull);
      expect(legacyDevice!.name, 'Legacy Core Router');
      expect(legacyDevice.notes, 'Legacy note');
      expect(legacyDevice.isIgmpQuerier, isFalse);
      expect(legacyDevice.lastQuerierSeen, isNull);
      expect(legacyDevice.igmpQuerierVersion, isNull);

      db.close();
    });

    test('markIgmpQuerier creates new switch entry, preserves existing device metadata, handles exclusive mode, and ignores invalid MACs', () async {
      final db = SharedDeviceDatabase();
      await db.init(dbPath: ':memory:');

      var notifications = 0;
      final sub = db.onDatabaseChanged.listen((_) => notifications++);

      final now = DateTime.now();

      // 1. Invalid MAC no-ops safely
      db.markIgmpQuerier('invalid_mac');
      expect(db.getDeviceCount(), 0);

      // 2. Mark unknown MAC -> creates switch entry with OUI vendor
      final t1 = now.subtract(const Duration(minutes: 2));
      db.markIgmpQuerier(
        '00:00:0C:11:22:33',
        seenAt: t1,
        igmpVersion: 'IGMPv2',
        sourceApp: 'igmp-tester',
      );

      final q1 = db.getDeviceByMac('00:00:0C:11:22:33')!;
      expect(q1.isIgmpQuerier, isTrue);
      expect(q1.deviceType, DeviceCategory.switchDevice.key);
      expect(q1.vendor, 'Cisco Systems, Inc.');
      expect(q1.name, 'IGMP Querier (00:00:0C:11:22:33)');
      expect(q1.lastQuerierSeen!.isUtc, isTrue);
      expect(q1.lastQuerierSeen, t1.toUtc());
      expect(q1.igmpQuerierVersion, 'IGMPv2');

      // 3. Pre-register existing device with custom name/notes, then mark querier
      db.upsertDevice(SharedDevice(
        macAddress: 'AA:BB:CC:DD:EE:FF',
        name: 'Core Distribution Switch',
        deviceType: 'switch',
        notes: 'MDF Rack 1',
        sourceApp: 'arp-scout',
        createdAt: now,
        updatedAt: now,
      ));

      final t2 = now.subtract(const Duration(seconds: 10));
      db.markIgmpQuerier(
        'aa-bb-cc-dd-ee-ff',
        seenAt: t2,
        igmpVersion: 'IGMPv3',
        sourceApp: 'socket-scout',
        exclusive: true,
      );

      final q2 = db.getDeviceByMac('AA:BB:CC:DD:EE:FF')!;
      expect(q2.name, 'Core Distribution Switch'); // Preserved
      expect(q2.notes, 'MDF Rack 1'); // Preserved
      expect(q2.isIgmpQuerier, isTrue);
      expect(q2.lastQuerierSeen, t2.toUtc());
      expect(q2.igmpQuerierVersion, 'IGMPv3');

      // Exclusive cleared q1
      expect(db.getDeviceByMac('00:00:0C:11:22:33')!.isIgmpQuerier, isFalse);

      // 4. Normal upsertDevice with default isIgmpQuerier=false does NOT wipe existing querier flag
      db.upsertDevice(SharedDevice(
        macAddress: 'AA:BB:CC:DD:EE:FF',
        name: 'Core Distribution Switch Updated',
        sourceApp: 'arp-scout',
        createdAt: now,
        updatedAt: now,
      ));
      final q2AfterUpsert = db.getDeviceByMac('AA:BB:CC:DD:EE:FF')!;
      expect(q2AfterUpsert.name, 'Core Distribution Switch Updated');
      expect(q2AfterUpsert.isIgmpQuerier, isTrue);
      expect(q2AfterUpsert.lastQuerierSeen, t2.toUtc());
      expect(q2AfterUpsert.igmpQuerierVersion, 'IGMPv3');

      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect(notifications, 1); // Coalesced synchronous burst

      db.close();
    });

    test('getIgmpQueriers, getAllDevices(onlyIgmpQueriers), updateDeviceDetails, and clearIgmpQuerier work as expected', () async {
      final db = SharedDeviceDatabase();
      await db.init(dbPath: ':memory:');

      final now = DateTime.now();
      final recent = now.subtract(const Duration(seconds: 30));
      final stale = now.subtract(const Duration(minutes: 20));

      db.markIgmpQuerier(
        '00:11:22:33:44:01',
        seenAt: stale,
        igmpVersion: 'IGMPv2',
        name: 'Stale Querier',
      );
      db.markIgmpQuerier(
        '00:11:22:33:44:02',
        seenAt: recent,
        igmpVersion: 'IGMPv3',
        name: 'Active Querier',
      );
      db.upsertDevice(SharedDevice(
        macAddress: '00:11:22:33:44:03',
        name: 'Regular Host',
        sourceApp: 'arp-scout',
        createdAt: now,
        updatedAt: now,
      ));

      final allQueriers = db.getIgmpQueriers();
      expect(allQueriers.length, 2);
      expect(allQueriers[0].macAddress, '00:11:22:33:44:02'); // Most recent first
      expect(allQueriers[1].macAddress, '00:11:22:33:44:01');

      final recentQueriers = db.getIgmpQueriers(
        activeWithin: const Duration(minutes: 5),
      );
      expect(recentQueriers.length, 1);
      expect(recentQueriers.first.macAddress, '00:11:22:33:44:02');

      final filteredDevices = db.getAllDevices(onlyIgmpQueriers: true);
      expect(filteredDevices.length, 2);

      // updateDeviceDetails on regular host flags it as querier
      db.updateDeviceDetails(
        '00:11:22:33:44:03',
        isIgmpQuerier: true,
        lastQuerierSeen: now,
        igmpQuerierVersion: 'IGMPv3',
      );
      expect(db.getIgmpQueriers().length, 3);

      // clearIgmpQuerier keeping lastQuerierSeen
      db.clearIgmpQuerier('00:11:22:33:44:02', clearLastSeen: false);
      final clearedKeep = db.getDeviceByMac('00:11:22:33:44:02')!;
      expect(clearedKeep.isIgmpQuerier, isFalse);
      expect(clearedKeep.lastQuerierSeen, recent.toUtc());
      expect(clearedKeep.igmpQuerierVersion, 'IGMPv3');

      // clearIgmpQuerier clearing lastQuerierSeen and version
      db.clearIgmpQuerier('00:11:22:33:44:01', clearLastSeen: true);
      final clearedAll = db.getDeviceByMac('00:11:22:33:44:01')!;
      expect(clearedAll.isIgmpQuerier, isFalse);
      expect(clearedAll.lastQuerierSeen, isNull);
      expect(clearedAll.igmpQuerierVersion, isNull);

      expect(db.getIgmpQueriers().length, 1);

      db.close();
    });
  });

  group('Concurrency, Coalescing, Consistency & Regressions', () {
    test('importBatch emits exactly one change notification regardless of batch size', () async {
      final db = SharedDeviceDatabase();
      await db.init(dbPath: ':memory:');

      var notifications = 0;
      final sub = db.onDatabaseChanged.listen((_) => notifications++);
      final now = DateTime.now().toUtc();

      final batch = List.generate(
        200,
        (i) => SharedDevice(
          macAddress: 'AA:BB:CC:00:${(i ~/ 256).toRadixString(16).padLeft(2, '0')}:${(i % 256).toRadixString(16).padLeft(2, '0')}',
          name: 'Batch Device $i',
          deviceType: 'Switch',
          sourceApp: 'csv-import',
          createdAt: now,
          updatedAt: now,
        ),
      );

      db.importBatch(batch);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      await sub.cancel();

      expect(db.getDeviceCount(), 200);
      expect(notifications, 1);
      db.close();
    });

    test('rapid async writes coalesce into leading and trailing notifications within throttle window', () async {
      final db = SharedDeviceDatabase(
        notifyThrottleDuration: const Duration(milliseconds: 60),
      );
      await db.init(dbPath: ':memory:');

      var notifications = 0;
      final sub = db.onDatabaseChanged.listen((_) => notifications++);
      final now = DateTime.now().toUtc();

      for (var i = 0; i < 10; i++) {
        db.upsertDevice(SharedDevice(
          macAddress: 'AA:00:00:00:00:${(i + 1).toRadixString(16).padLeft(2, '0')}',
          name: 'Node $i',
          sourceApp: 'test',
          createdAt: now,
          updatedAt: now,
        ));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }

      // Immediately after burst, only leading notification should have fired
      expect(notifications, 1);

      // After throttle window expires, trailing notification fires
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(notifications, 2);

      await sub.cancel();
      db.close();
    });

    test('device_type is normalized to lowercase on upsert, importBatch, fromMap, and v2 migration', () {
      final legacySqlite = sqlite3.openInMemory();
      legacySqlite.execute('''
        CREATE TABLE shared_devices (
          mac_address TEXT PRIMARY KEY NOT NULL,
          name TEXT NOT NULL,
          vendor TEXT,
          device_type TEXT,
          notes TEXT,
          source_app TEXT NOT NULL,
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL
        );
      ''');
      final iso = DateTime.now().toUtc().toIso8601String();
      legacySqlite.execute('''
        INSERT INTO shared_devices (
          mac_address, name, vendor, device_type, notes, source_app, created_at, updated_at
        ) VALUES
          ('00:11:22:33:44:01', 'Legacy Switch', 'Cisco', '  Switch  ', NULL, 'csv', ?, ?),
          ('00:11:22:33:44:02', 'Device 00:11:22:33:44:02', NULL, 'ROUTER', NULL, 'arp', ?, ?);
      ''', [iso, iso, iso, iso]);

      final db = SharedDeviceDatabase(customDb: legacySqlite);

      // Verify PRAGMA user_version upgraded to currentSchemaVersion
      final uv = legacySqlite.select('PRAGMA user_version;').first.columnAt(0);
      expect(uv, SharedDeviceDatabase.currentSchemaVersion);

      // Migrated mixed-case rows are now queryable by lowercase key
      final switches = db.getAllDevices(deviceType: 'switch');
      expect(switches.map((d) => d.macAddress), ['00:11:22:33:44:01']);
      expect(switches.first.deviceType, 'switch');

      final routers = db.getAllDevices(deviceType: 'Router');
      expect(routers.map((d) => d.macAddress), ['00:11:22:33:44:02']);

      // Backfilled has_custom_name filters in SQL
      final customNamed = db.getAllDevices(hideDefaultNamed: true);
      expect(customNamed.map((d) => d.macAddress), ['00:11:22:33:44:01']);

      // New upserts & fromMap normalize casing too
      final now = DateTime.now().toUtc();
      db.upsertDevice(SharedDevice(
        macAddress: '00:11:22:33:44:03',
        name: 'Stage Switch',
        deviceType: '  Switch ',
        sourceApp: 'launcher',
        createdAt: now,
        updatedAt: now,
      ));
      expect(db.getAllDevices(deviceType: 'switch').length, 2);

      final fromMap = SharedDevice.fromMap({
        'mac_address': '00:11:22:33:44:04',
        'device_type': '  Camera ',
      });
      expect(fromMap.deviceType, 'camera');

      db.close();
    });

    test('upsertDevice and importBatch silently reject invalid MAC addresses', () async {
      final db = SharedDeviceDatabase();
      await db.init(dbPath: ':memory:');

      var notifications = 0;
      final sub = db.onDatabaseChanged.listen((_) => notifications++);
      final now = DateTime.now().toUtc();

      db.upsertDevice(SharedDevice(
        macAddress: 'not-a-mac',
        name: 'Bad Device',
        sourceApp: 'test',
        createdAt: now,
        updatedAt: now,
      ));
      db.upsertDevice(SharedDevice(
        macAddress: '00:00:00:00:00:00',
        name: 'Zero MAC',
        sourceApp: 'test',
        createdAt: now,
        updatedAt: now,
      ));

      await Future<void>.delayed(Duration.zero);
      expect(db.getDeviceCount(), 0);
      expect(notifications, 0);

      // importBatch skips invalid rows and inserts valid ones
      db.importBatch([
        SharedDevice(
          macAddress: 'junk',
          name: 'Invalid',
          sourceApp: 'csv',
          createdAt: now,
          updatedAt: now,
        ),
        SharedDevice(
          macAddress: 'AA:BB:CC:DD:EE:01',
          name: 'Valid',
          sourceApp: 'csv',
          createdAt: now,
          updatedAt: now,
        ),
      ]);
      expect(db.getDeviceCount(), 1);
      expect(db.getDeviceByMac('AA:BB:CC:DD:EE:01'), isNotNull);

      await sub.cancel();
      db.close();
    });

    test('LIKE search escapes % and _ wildcards literally', () async {
      final db = SharedDeviceDatabase();
      await db.init(dbPath: ':memory:');
      final now = DateTime.now().toUtc();

      db.importBatch([
        SharedDevice(
          macAddress: 'AA:BB:CC:00:00:01',
          name: 'FOH_Switch_100%',
          sourceApp: 'test',
          createdAt: now,
          updatedAt: now,
        ),
        SharedDevice(
          macAddress: 'AA:BB:CC:00:00:02',
          name: 'Plain Router',
          sourceApp: 'test',
          createdAt: now,
          updatedAt: now,
        ),
      ]);

      final underscoreMatches = db.getAllDevices(query: '_');
      expect(underscoreMatches.map((d) => d.name), ['FOH_Switch_100%']);

      final percentMatches = db.getAllDevices(query: '%');
      expect(percentMatches.map((d) => d.name), ['FOH_Switch_100%']);

      db.close();
    });

    test('markIgmpQuerier falls back to OUI lookup when vendor is empty or whitespace', () async {
      final db = SharedDeviceDatabase();
      await db.init(dbPath: ':memory:');

      db.markIgmpQuerier(
        '00:00:0C:11:22:33',
        vendor: '   ',
        igmpVersion: 'IGMPv2',
      );
      final q = db.getDeviceByMac('00:00:0C:11:22:33')!;
      expect(q.vendor, 'Cisco Systems, Inc.');
      expect(q.createdAt.isUtc, isTrue);
      expect(q.updatedAt.isUtc, isTrue);
      expect(q.lastQuerierSeen!.isUtc, isTrue);

      db.close();
    });

    test('close resets singleton and allows re-init with live change stream', () async {
      final first = SharedDeviceDatabase.instance;
      await first.init(dbPath: ':memory:');
      first.close();

      // Singleton was reset on close
      final second = SharedDeviceDatabase.instance;
      expect(identical(first, second), isFalse);

      // Re-init on a previously closed instance reopens onDatabaseChanged
      await first.init(dbPath: ':memory:');
      var fired = false;
      final sub = first.onDatabaseChanged.listen((_) => fired = true);
      final now = DateTime.now().toUtc();
      first.upsertDevice(SharedDevice(
        macAddress: 'AA:BB:CC:DD:EE:11',
        name: 'Reopened Device',
        sourceApp: 'test',
        createdAt: now,
        updatedAt: now,
      ));
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect(fired, isTrue);

      first.close();
      second.close();
    });

    test('two connections migrate and write concurrently to one file-backed WAL database', () async {
      final tempDir = Directory.systemTemp.createTempSync('ns_concurrent_');
      final dbPath = p.join(tempDir.path, 'shared_devices.db');

      try {
        // Seed a legacy schema at user_version = 0
        final raw = sqlite3.open(dbPath);
        raw.execute('''
          CREATE TABLE shared_devices (
            mac_address TEXT PRIMARY KEY NOT NULL,
            name TEXT NOT NULL,
            vendor TEXT,
            device_type TEXT,
            notes TEXT,
            source_app TEXT NOT NULL,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL
          );
        ''');
        raw.close();

        final db1 = SharedDeviceDatabase();
        final db2 = SharedDeviceDatabase();

        // Both open & migrate the same file
        await Future.wait([
          db1.init(dbPath: dbPath),
          db2.init(dbPath: dbPath),
        ]);

        final now = DateTime.now().toUtc();
        // Interleave concurrent writes from both connections
        for (var i = 0; i < 20; i++) {
          db1.markIgmpQuerier(
            '00:00:0C:00:00:${(i + 1).toRadixString(16).padLeft(2, '0')}',
            exclusive: i.isEven,
          );
          db2.importBatch([
            SharedDevice(
              macAddress: 'AA:BB:CC:00:01:${(i + 1).toRadixString(16).padLeft(2, '0')}',
              name: 'App2 Device $i',
              deviceType: 'Switch',
              sourceApp: 'app2',
              createdAt: now,
              updatedAt: now,
            ),
          ]);
        }

        expect(db1.getDeviceCount(), 40);
        expect(db2.getDeviceCount(), 40);

        db1.close();
        db2.close();
      } finally {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      }
    });

    test('has_custom_name stays synchronized on updateDeviceName and updateDeviceDetails', () async {
      final db = SharedDeviceDatabase();
      await db.init(dbPath: ':memory:');
      final now = DateTime.now().toUtc();

      db.upsertDevice(SharedDevice(
        macAddress: '11:22:33:44:55:66',
        name: 'Device 11:22:33:44:55:66',
        sourceApp: 'arp',
        createdAt: now,
        updatedAt: now,
      ));
      expect(db.getAllDevices(hideDefaultNamed: true), isEmpty);

      db.updateDeviceName('11:22:33:44:55:66', 'FOH Console');
      expect(db.getAllDevices(hideDefaultNamed: true).length, 1);

      db.updateDeviceDetails('11:22:33:44:55:66', name: 'Unknown Device');
      expect(db.getAllDevices(hideDefaultNamed: true), isEmpty);

      db.close();
    });
  });
}
