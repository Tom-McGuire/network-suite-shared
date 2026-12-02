import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:network_suite_shared/network_suite_shared.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  group('SharedSyslogEvent Model', () {
    test('constructs with defaults, converts timestamps, copyWith, toMap/fromMap, and equality', () {
      const epochMs = 1764458400000;
      const event = SharedSyslogEvent(
        id: 42,
        receivedAtMs: epochMs,
        deviceTimestamp: 'Nov 29 23:20:00',
        sourceIp: '192.168.1.10',
        sourceMac: '00:1A:2B:3C:4D:5E',
        hostname: 'core-sw01',
        appName: 'LINK',
        facility: 23,
        severity: 4,
        parsedPort: '24',
        message: 'Port 24 link down',
        rawPayload: '<188>Nov 29 23:20:00 core-sw01 LINK: Port 24 link down',
        ingestedBy: 'syslog-server',
      );

      expect(event.receivedAtUtc.isUtc, isTrue);
      expect(event.receivedAtUtc.millisecondsSinceEpoch, epochMs);
      expect(event.receivedAt.millisecondsSinceEpoch, epochMs);

      final map = event.toMap();
      expect(map['id'], 42);
      expect(map['received_at_ms'], epochMs);
      expect(map['source_ip'], '192.168.1.10');
      expect(map['source_mac'], '00:1A:2B:3C:4D:5E');
      expect(map['facility'], 23);
      expect(map['severity'], 4);
      expect(map['parsed_port'], '24');
      expect(map['ingested_by'], 'syslog-server');

      final restored = SharedSyslogEvent.fromMap(map);
      expect(restored, equals(event));
      expect(restored.hashCode, equals(event.hashCode));
      expect(event.toString(), contains('192.168.1.10'));

      final modified = event.copyWith(
        id: 43,
        severity: 2,
        message: 'Port 24 link up',
        parsedPort: '25',
      );
      expect(modified.id, 43);
      expect(modified.severity, 2);
      expect(modified.message, 'Port 24 link up');
      expect(modified.parsedPort, '25');
      expect(modified, isNot(equals(event)));

      final minimal = SharedSyslogEvent.fromMap(const {});
      expect(minimal.id, isNull);
      expect(minimal.receivedAtMs, 0);
      expect(minimal.facility, 1);
      expect(minimal.severity, 6);
      expect(minimal.ingestedBy, 'unknown');
    });
  });

  group('SharedLogDatabase Lifecycle & Schema', () {
    test('default path, singleton, uninitialized guards, customPath, and customDb', () async {
      final defaultPath = SharedLogDatabase.getDefaultDatabasePath();
      expect(defaultPath, endsWith('shared_logs.db'));
      expect(defaultPath, contains('NetworkSuite'));

      final singleton = SharedLogDatabase.instance;
      expect(SharedLogDatabase.instance, same(singleton));

      final uninit = SharedLogDatabase(customPath: ':memory:');
      expect(uninit.isInitialized, isFalse);
      expect(uninit.databasePath, ':memory:');
      expect(await uninit.getLatestEventId(), 0);
      expect(await uninit.getEventsAfterId(0), isEmpty);
      expect(await uninit.getEventsInRange(0, 1000), isEmpty);
      expect(await uninit.getRecentEvents(), isEmpty);
      expect(await uninit.pruneOldEvents(), 0);
      expect(
        () => uninit.insertEvent(
          const SharedSyslogEvent(
            receivedAtMs: 1000,
            sourceIp: '10.0.0.1',
            message: 'test',
            ingestedBy: 'test',
          ),
        ),
        throwsStateError,
      );
      expect(
        () => uninit.insertBatch([
          const SharedSyslogEvent(
            receivedAtMs: 1000,
            sourceIp: '10.0.0.1',
            message: 'test',
            ingestedBy: 'test',
          ),
        ]),
        throwsStateError,
      );
      uninit.dispose();

      // customDb constructor creates table & all indexes
      final rawDb = sqlite3.openInMemory();
      final db = SharedLogDatabase(customDb: rawDb);
      expect(db.isInitialized, isTrue);

      final objects = rawDb
          .select("SELECT name FROM sqlite_master WHERE type IN ('table', 'index');")
          .map((r) => r['name'] as String)
          .toSet();
      expect(
        objects,
        containsAll([
          'syslog_events',
          'idx_syslog_received_ms',
          'idx_syslog_source_ip',
          'idx_syslog_severity',
        ]),
      );

      db.close();
      expect(db.isInitialized, isFalse);
    });
  });

  group('SharedLogDatabase CRUD, Queries & Pruning', () {
    late SharedLogDatabase db;

    setUp(() async {
      db = SharedLogDatabase();
      await db.init(dbPath: ':memory:');
    });

    tearDown(() {
      db.dispose();
    });

    test('insertEvent normalizes MAC, returns incrementing IDs, and notifies listeners', () async {
      var notifications = 0;
      final sub = db.onLogsChanged.listen((_) => notifications++);

      expect(await db.getLatestEventId(), 0);

      final id1 = await db.insertEvent(
        const SharedSyslogEvent(
          receivedAtMs: 1000,
          sourceIp: '10.0.0.1',
          sourceMac: 'aa-bb-cc-dd-ee-ff',
          hostname: 'sw-core',
          appName: 'STP',
          facility: 16,
          severity: 5,
          parsedPort: '4',
          message: 'Topology change on Gi1/0/4',
          rawPayload: '<133>Topology change on Gi1/0/4',
          ingestedBy: 'syslog-server',
        ),
      );
      final id2 = await db.insertEvent(
        const SharedSyslogEvent(
          receivedAtMs: 2000,
          sourceIp: '10.0.0.2',
          message: 'Second event',
          ingestedBy: 'syslog-server',
        ),
      );

      expect(id1, 1);
      expect(id2, 2);
      expect(await db.getLatestEventId(), 2);

      final all = await db.getEventsAfterId(0);
      expect(all.length, 2);
      expect(all[0].id, 1);
      expect(all[0].sourceMac, 'AA:BB:CC:DD:EE:FF');
      expect(all[0].parsedPort, '4');
      expect(all[1].id, 2);
      expect(all[1].sourceMac, isNull);

      // Two immediate inserts are coalesced/throttled: leading fires now,
      // trailing fires after throttle window.
      await Future<void>.delayed(Duration.zero);
      expect(notifications, 1);
      await Future<void>.delayed(const Duration(milliseconds: 140));
      await sub.cancel();
      expect(notifications, 2);
    });

    test('insertBatch writes atomically and supports filtering in getEventsAfterId, getEventsInRange, and getRecentEvents', () async {
      await db.insertBatch(const []);
      expect(await db.getLatestEventId(), 0);

      await db.insertBatch([
        const SharedSyslogEvent(
          receivedAtMs: 1000,
          sourceIp: '10.0.0.1',
          severity: 6, // INFO
          message: 'Info 1',
          ingestedBy: 'syslog-server',
        ),
        const SharedSyslogEvent(
          receivedAtMs: 2000,
          sourceIp: '10.0.0.1',
          severity: 3, // ERR
          message: 'Error 1',
          ingestedBy: 'syslog-server',
        ),
        const SharedSyslogEvent(
          receivedAtMs: 3000,
          sourceIp: '10.0.0.2',
          severity: 2, // CRIT
          message: 'Crit 2',
          ingestedBy: 'syslog-server',
        ),
        const SharedSyslogEvent(
          receivedAtMs: 4000,
          sourceIp: '10.0.0.1',
          severity: 7, // DEBUG
          message: 'Debug 1',
          ingestedBy: 'syslog-server',
        ),
      ]);

      expect(await db.getLatestEventId(), 4);

      // getEventsAfterId with cursor + filters
      final after1 = await db.getEventsAfterId(1);
      expect(after1.map((e) => e.id), [2, 3, 4]);

      final after0Filtered = await db.getEventsAfterId(
        0,
        sourceIp: '10.0.0.1',
        maxSeverity: 4,
      );
      expect(after0Filtered.length, 1);
      expect(after0Filtered.first.message, 'Error 1');

      expect(await db.getEventsAfterId(0, limit: 0), isEmpty);

      // getEventsInRange
      final inRange = await db.getEventsInRange(1500, 3500);
      expect(inRange.map((e) => e.message), ['Error 1', 'Crit 2']);

      final inRangeFiltered = await db.getEventsInRange(
        1000,
        4000,
        sourceIp: '10.0.0.2',
        maxSeverity: 2,
      );
      expect(inRangeFiltered.length, 1);
      expect(inRangeFiltered.first.message, 'Crit 2');

      expect(await db.getEventsInRange(4000, 1000), isEmpty);
      expect(await db.getEventsInRange(1000, 4000, limit: 0), isEmpty);

      // getRecentEvents (newest first)
      final recent2 = await db.getRecentEvents(limit: 2);
      expect(recent2.map((e) => e.message), ['Debug 1', 'Crit 2']);

      final recentFiltered = await db.getRecentEvents(
        sourceIp: '10.0.0.1',
        maxSeverity: 6,
      );
      expect(recentFiltered.map((e) => e.message), ['Error 1', 'Info 1']);
      expect(await db.getRecentEvents(limit: 0), isEmpty);
    });

    test('pruneOldEvents removes expired rows by maxAge and oldest excess rows by maxRows', () async {
      final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
      final oldMs = nowMs - const Duration(days: 10).inMilliseconds;

      await db.insertBatch([
        SharedSyslogEvent(
          receivedAtMs: oldMs,
          sourceIp: '10.0.0.1',
          message: 'Expired 1',
          ingestedBy: 'syslog-server',
        ),
        SharedSyslogEvent(
          receivedAtMs: oldMs + 1000,
          sourceIp: '10.0.0.1',
          message: 'Expired 2',
          ingestedBy: 'syslog-server',
        ),
        SharedSyslogEvent(
          receivedAtMs: nowMs - 3000,
          sourceIp: '10.0.0.1',
          message: 'Fresh 1',
          ingestedBy: 'syslog-server',
        ),
        SharedSyslogEvent(
          receivedAtMs: nowMs - 2000,
          sourceIp: '10.0.0.1',
          message: 'Fresh 2',
          ingestedBy: 'syslog-server',
        ),
        SharedSyslogEvent(
          receivedAtMs: nowMs - 1000,
          sourceIp: '10.0.0.1',
          message: 'Fresh 3',
          ingestedBy: 'syslog-server',
        ),
      ]);

      // 1. Prune by age (7 days) -> removes 2 expired rows
      final deletedByAge = await db.pruneOldEvents(
        maxAge: const Duration(days: 7),
        maxRows: 100,
      );
      expect(deletedByAge, 2);

      var remaining = await db.getEventsAfterId(0);
      expect(remaining.map((e) => e.message), ['Fresh 1', 'Fresh 2', 'Fresh 3']);

      // 2. Prune by maxRows (keep newest 2) -> removes Fresh 1
      var prunedNotification = false;
      final sub = db.onLogsChanged.listen((_) => prunedNotification = true);
      final deletedByCap = await db.pruneOldEvents(
        maxAge: const Duration(days: 7),
        maxRows: 2,
      );
      expect(deletedByCap, 1);

      remaining = await db.getEventsAfterId(0);
      expect(remaining.map((e) => e.message), ['Fresh 2', 'Fresh 3']);

      await Future<void>.delayed(const Duration(milliseconds: 140));
      await sub.cancel();
      expect(prunedNotification, isTrue);

      // 3. Pruning when nothing to delete returns 0
      expect(await db.pruneOldEvents(maxAge: const Duration(days: 7), maxRows: 10), 0);
    });

    test('high-rate insertEvent bursts are throttled and dispose/re-init resets cleanly', () async {
      final throttled = SharedLogDatabase(
        notifyThrottleDuration: const Duration(milliseconds: 80),
      );
      await throttled.init(dbPath: ':memory:');

      var count = 0;
      final sub = throttled.onLogsChanged.listen((_) => count++);

      for (var i = 0; i < 40; i++) {
        await throttled.insertEvent(
          SharedSyslogEvent(
            receivedAtMs: 1000 + i,
            sourceIp: '10.0.0.1',
            message: 'Burst $i',
            ingestedBy: 'syslog-server',
          ),
        );
      }

      await Future<void>.delayed(const Duration(milliseconds: 120));
      await sub.cancel();
      expect(count, lessThanOrEqualTo(2));
      expect(count, greaterThanOrEqualTo(1));

      // Dispose and re-init reopens the stream cleanly
      throttled.dispose();
      await throttled.init(dbPath: ':memory:');
      var reopenedFired = false;
      final sub2 = throttled.onLogsChanged.listen((_) => reopenedFired = true);
      await throttled.insertEvent(
        const SharedSyslogEvent(
          receivedAtMs: 5000,
          sourceIp: '10.0.0.1',
          message: 'After reopen',
          ingestedBy: 'syslog-server',
        ),
      );
      await Future<void>.delayed(Duration.zero);
      await sub2.cancel();
      expect(reopenedFired, isTrue);
      throttled.dispose();
    });
  });

  group('SharedLogDatabase Cross-Connection WAL & PRAGMA data_version Watcher', () {
    test('concurrent WAL reader detects external writes via PRAGMA data_version', () async {
      final tempDir = Directory.systemTemp.createTempSync('shared_logs_wal_');
      final dbPath = p.join(tempDir.path, 'nested', 'shared_logs.db');

      final reader = SharedLogDatabase(
        pollInterval: const Duration(milliseconds: 40),
      );
      final writer = SharedLogDatabase(
        pollInterval: const Duration(milliseconds: 40),
      );

      try {
        await writer.init(dbPath: dbPath);
        await reader.init(dbPath: dbPath);

        expect(File(dbPath).existsSync(), isTrue);

        final changeCompleter = Completer<void>();
        final sub = reader.onLogsChanged.listen((_) {
          if (!changeCompleter.isCompleted) {
            changeCompleter.complete();
          }
        });

        final cursor = await reader.getLatestEventId();
        expect(cursor, 0);

        // Writer commits a batch from a separate SQLite connection
        await writer.insertBatch([
          SharedSyslogEvent(
            receivedAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
            sourceIp: '192.168.10.1',
            hostname: 'stage-sw01',
            severity: 3,
            parsedPort: '12',
            message: 'PoE overload on port 12',
            ingestedBy: 'syslog-server',
          ),
        ]);

        // Reader's PRAGMA data_version watcher should fire onLogsChanged
        await changeCompleter.future.timeout(const Duration(seconds: 2));
        await sub.cancel();

        final tailed = await reader.getEventsAfterId(cursor);
        expect(tailed.length, 1);
        expect(tailed.first.hostname, 'stage-sw01');
        expect(tailed.first.parsedPort, '12');
        expect(tailed.first.message, 'PoE overload on port 12');
      } finally {
        reader.dispose();
        writer.dispose();
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      }
    });
  });
}
