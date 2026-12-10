## 1.3.0

* **Shared fixture power database (`fixture_power.db`):** Added `SharedFixturePowerDatabase`, `VoltageBand` (`110-120V`, `230-240V`, `277V`), immutable steady-state & inrush telemetry models (`FixturePowerRecord`, `FixtureStateTelemetry`, `FixtureLoadState`, `FixtureInrushTelemetry`), and `.fixture.json` / `.fixturepack.json` (`schema_version: "1.2"`) interchange (`FixturePowerInterchange`).
* **Cross-process concurrency & safety:** Reuses `SharedDeviceDatabase.getDefaultDirectoryPath()`, `runImmediateWriteTransaction` (`BEGIN IMMEDIATE`), `CoalescedChangeNotifier`, `PRAGMA data_version` polling (`onFixturesChanged`), `PRAGMA busy_timeout = 5000` before `WAL`, `PRAGMA foreign_keys = ON`, `PRAGMA user_version = 1`, and `ON CONFLICT(id) DO UPDATE` so child telemetry blocks are never cascade-wiped on metadata updates.
* **Smart merge & cross-voltage guard:** Added `analyzeImport`, `importRecords`, `importJson`, `mergeStatesBlock`, and `mergeInrushBlock` with automatic same-band missing-block merging, conflict resolution (`overwriteWithIncoming`, `keepLocal`, `importAsVariant`), and cross-voltage-band merge blocking.

## 1.2.0

* **Multi-range target parser:** Added `TargetRangeParser`, `TargetExpansionResult`, and `ParsedTargetSegment` (`lib/src/network/target_range_parser.dart`) to parse comma/`&`/semicolon/newline-delimited IPv4 target lists across CIDR (`/8`–`/32`), shorthand 3-octet CIDR (`10.101.100/23` -> `10.101.100.0/23`), short/full hyphen ranges, and single IPv4s, with `LinkedHashSet<int>` deduplication, configurable host cap (`defaultMaxHosts = 2048`, max `4096`), truncation reporting, and non-throwing invalid token tracking.

## 1.1.0

* **Database concurrency & migrations:** Switched all SQLite write transactions to `BEGIN IMMEDIATE` with autocommit-guarded rollbacks via a shared helper, and moved `SharedDeviceDatabase` schema migrations to `PRAGMA user_version` inside an immediate transaction to prevent cross-process startup races.
* **Change-notification coalescing:** `importBatch` now emits a single change notification after commit, and both `SharedDeviceDatabase` and `SharedLogDatabase` coalesce microtask bursts and throttle rapid notifications (default 100 ms, configurable).
* **Data consistency & SQL filtering:** Normalized `device_type` to lowercase on write and via a v2 migration, standardized all persisted timestamps to UTC ISO-8601, rejected invalid MAC addresses in `upsertDevice`/`importBatch`, escaped `LIKE` wildcards (`%`, `_`, `\`), persisted `has_custom_name` for SQL-side filtering, fixed empty vendor fallback in `markIgmpQuerier`, and made `close()`/`init()` safely reusable on singletons and instances.
* **PCAP streaming & large-file reader:** Rebuilt `StreamingPcapParser` on a compacting `Uint8List` buffer with zero-copy `ByteData` header views, added desync detection (`isDesynced`, `desyncCount`, `lastDesyncReason`, `onDesync`), allowed `inclLen == 0`, derived automatic max packet size from header/IDB `snaplen`, masked classic PCAP FCS link-type bits (`& 0x0FFFFFFF`), optimized EPB timestamp math to avoid `BigInt` allocations on normal timestamps, and added `PcapBinaryReader.readFile` for constant-memory streaming from disk.
* **ARP cache & capture locator improvements:** Stopped filtering valid `.0`/`.255` hosts by default in `ArpCacheParser` and added optional subnet `prefixLength` filtering, added 5-second kill-on-timeout protection for external OS processes, detected Windows Npcap `AdminOnly` registry mode when non-elevated, and shell-quoted paths in Linux remediation commands.
* **Dependencies:** Removed end-of-life `sqlite3_flutter_libs` stub and constrained `material_ui` to `^1.11.0`.

## 1.0.0

* Initial release of `network_suite_shared` with shared device & syslog SQLite WAL databases, OUI lookup, cross-platform ARP parser, PCAP/PCAPNG binary reader, and capture binary locator.
