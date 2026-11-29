# Specification: Shared WAL-Mode Syslog Database (`shared_logs.db`) in `network_suite_shared`

## 1. Overview & Goal
Add a dedicated, multi-process **SQLite WAL-mode log database (`shared_logs.db`)** to `network_suite_shared` so **Syslog-Server / Syslog-Scout** can write incoming switch and device syslog messages once while companion applications (**Show-Scout**, and in the future **Packet-Scout** and **TShark-Interface**) can concurrently read, tail, and query those logs with zero UDP port 514 conflicts.

Keeping logs in a dedicated `shared_logs.db` file (alongside `shared_devices.db` inside `SharedDeviceDatabase.getDefaultDirectoryPath()`) prevents high-volume syslog traffic from slowing down `shared_devices.db` lookups and enables clean retention pruning.

---

## 2. Database Location & Concurrency Settings
- **Default Path**: `p.join(SharedDeviceDatabase.getDefaultDirectoryPath(), 'shared_logs.db')`
  - Linux: `~/.local/share/NetworkSuite/shared_logs.db`
  - Windows: `%LOCALAPPDATA%\NetworkSuite\shared_logs.db`
  - macOS: `~/Library/Application Support/NetworkSuite/shared_logs.db`
- **SQLite PRAGMAs**:
  - `PRAGMA journal_mode = WAL;`
  - `PRAGMA busy_timeout = 5000;`
  - `PRAGMA synchronous = NORMAL;`
- **Cross-Process Change Detection**:
  - Mirror `SharedDeviceDatabase`'s `PRAGMA data_version` polling (`Duration(milliseconds: 500)` or `Duration(seconds: 1)`) exposing `Stream<void> get onLogsChanged`.

---

## 3. SQLite Schema

```sql
CREATE TABLE IF NOT EXISTS syslog_events (
  id                INTEGER PRIMARY KEY AUTOINCREMENT,
  received_at_ms    INTEGER NOT NULL,   -- Local PC UTC epoch ms (reliable even when switch NTP drifts)
  device_timestamp  TEXT,               -- Raw RFC 3164/5424 timestamp reported by the device
  source_ip         TEXT NOT NULL,
  source_mac        TEXT,               -- Optional resolved MAC for joining with shared_devices.db
  hostname          TEXT,
  app_name          TEXT,
  facility          INTEGER NOT NULL DEFAULT 1,
  severity          INTEGER NOT NULL DEFAULT 6, -- 0 (EMERG) .. 7 (DEBUG)
  parsed_port       TEXT,               -- Optional normalized port hint (e.g., '4', '24')
  message           TEXT NOT NULL,
  raw_payload       TEXT,
  ingested_by       TEXT NOT NULL       -- e.g., 'syslog-server', 'arp-scout', 'multicast-scout'
);

CREATE INDEX IF NOT EXISTS idx_syslog_received_ms ON syslog_events(received_at_ms);
CREATE INDEX IF NOT EXISTS idx_syslog_source_ip   ON syslog_events(source_ip, received_at_ms);
CREATE INDEX IF NOT EXISTS idx_syslog_severity    ON syslog_events(severity, received_at_ms);
```

---

## 4. Public Dart API (`lib/network_suite_shared.dart`)

Export two new files:
1. `lib/src/models/shared_syslog_event.dart` (`SharedSyslogEvent` immutable model with `id`, `receivedAtMs`, `deviceTimestamp`, `sourceIp`, `sourceMac`, `hostname`, `appName`, `facility`, `severity`, `parsedPort`, `message`, `rawPayload`, `ingestedBy`, plus `toMap()` / `fromRow()`).
2. `lib/src/database/shared_log_database.dart` (`SharedLogDatabase` singleton + injectable `customDb` / `customPath` for testing):
   - `Future<void> init({String? dbPath})`
   - `void dispose()`
   - `Stream<void> get onLogsChanged`
   - `Future<int> insertEvent(SharedSyslogEvent event)`
   - `Future<void> insertBatch(List<SharedSyslogEvent> events)` — executes inside a single `BEGIN IMMEDIATE ... COMMIT` transaction for high-throughput batch writes.
   - `Future<int> getLatestEventId()` — returns max `id` (or `0` if empty), allowing live readers like `Show-Scout` to start tailing from "now" or from a saved cursor.
   - `Future<List<SharedSyslogEvent>> getEventsAfterId(int lastId, {int limit = 500, String? sourceIp, int? maxSeverity})`
   - `Future<List<SharedSyslogEvent>> getEventsInRange(int startMs, int endMs, {String? sourceIp, int? maxSeverity, int limit = 5000})`
   - `Future<List<SharedSyslogEvent>> getRecentEvents({int limit = 200, String? sourceIp, int? maxSeverity})`
   - `Future<int> pruneOldEvents({Duration maxAge = const Duration(days: 7), int maxRows = 250000})` — removes expired/excess rows safely so disk usage stays bounded.

---

## 5. Testing & Verification
- Add comprehensive unit tests in `test/shared_log_database_test.dart` covering:
  - Schema creation, single & transactional batch inserts (`insertBatch`).
  - `getEventsAfterId`, `getEventsInRange`, `getRecentEvents` with `sourceIp` and `maxSeverity` filters.
  - `pruneOldEvents` by age and by `maxRows` cap.
  - Cross-connection WAL concurrent read/write and `PRAGMA data_version` change notification.
- Run `dart analyze` and `dart test` with zero errors.
