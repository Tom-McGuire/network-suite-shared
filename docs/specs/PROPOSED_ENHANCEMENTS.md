# Network Suite Shared (`network_suite_shared`) — Plumbing Consolidation

## Issue 1: Consolidate Common OS Network Utilities into `network_suite_shared`

### Summary
Extract duplicated low-level OS parsing and capture helpers across the Network Suite repositories into `network_suite_shared` to reduce maintenance overhead and ensure consistent cross-platform behavior.

### Duplicated Modules Identified Across Repos

1. **Kernel ARP Cache Parser & IEEE OUI Resolver**
   - Currently duplicated across `ARP-Scout` (`subnet_scanner_service.dart`, `oui_lookup_service.dart`), `Net-Route-Scout` (`arp_service.dart`), and `Net-Services` (WOL ARP IP-to-MAC resolver).
   - *Action:* Move OS `arp -a` / `ip neigh` parsing and the offline IEEE OUI lookup table into `network_suite_shared`.

2. **PCAP / PCAPNG Binary Stream Reader**
   - Currently implemented separately in `Packet-Inspector` and `Socket-Scout` (`pcap_binary_reader.dart`).
   - *Action:* Standardize a shared zero-copy `PcapBinaryReader` in `network_suite_shared` supporting classic `.pcap` and `.pcapng` formats.

3. **External Capture Binary Locator (`tshark` / `dumpcap` / `tcpdump`)**
   - Currently implemented in `TShark-Interface`, `Socket-Scout`, `IGMP-Tester`, and `Net-App-Launcher` dependency diagnostics.
   - *Action:* Provide a unified binary discovery and `setcap` / Npcap permission check helper in `network_suite_shared`.

4. **Shared IGMP Querier Metadata in `shared_devices.db`**
   - *Action:* Add an optional `is_igmp_querier` / `last_querier_seen` attribute or tag in `shared_devices.db` so `IGMP-Tester` and `Socket-Scout` can flag active querier switches for display in `ARP-Scout` and `Net-Route-Scout`.

### Acceptance Criteria
- [ ] Shared ARP/OUI, PCAP reader, and capture binary locator modules published in `network_suite_shared` with unit tests.
- [ ] Consumer apps migrated incrementally without breaking standalone compilation.
