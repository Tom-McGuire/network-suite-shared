import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:network_suite_shared/network_suite_shared.dart';

void main() {
  group('ArpCacheEntry Model', () {
    test('resolves vendor, isStatic, copyWith, toString, and equality', () {
      const entry1 = ArpCacheEntry(
        ipAddress: '192.168.1.1',
        macAddress: '00:00:0C:11:22:33',
        arpType: 'static',
        interfaceName: 'eth0',
        rawLine: '192.168.1.1 dev eth0 lladdr 00:00:0c:11:22:33 PERMANENT',
      );

      expect(entry1.vendor, 'Cisco Systems, Inc.');
      expect(entry1.isStatic, isTrue);
      expect(entry1.copyWith(arpType: 'permanent').isStatic, isTrue);
      expect(entry1.copyWith(arpType: 'dynamic').isStatic, isFalse);

      final updated = entry1.copyWith(
        ipAddress: '192.168.1.2',
        macAddress: 'F0:18:98:AA:BB:CC',
        interfaceName: 'en0',
        rawLine: 'raw',
      );
      expect(updated.ipAddress, '192.168.1.2');
      expect(updated.vendor, 'Apple, Inc.');
      expect(updated.interfaceName, 'en0');

      const sameAsEntry1 = ArpCacheEntry(
        ipAddress: '192.168.1.1',
        macAddress: '00:00:0C:11:22:33',
        arpType: 'static',
        interfaceName: 'eth0',
        rawLine: '192.168.1.1 dev eth0 lladdr 00:00:0c:11:22:33 PERMANENT',
      );
      expect(entry1, equals(sameAsEntry1));
      expect(entry1.hashCode, equals(sameAsEntry1.hashCode));
      expect(entry1, isNot(equals(updated)));
      expect(entry1, isNot(equals(entry1.copyWith(macAddress: 'AA:BB:CC:DD:EE:FF'))));
      expect(entry1, isNot(equals(entry1.copyWith(arpType: 'dynamic'))));
      expect(entry1, isNot(equals(entry1.copyWith(interfaceName: 'wlan0'))));
      expect(entry1, isNot(equals(entry1.copyWith(rawLine: 'other'))));
      expect(entry1.toString(), contains('192.168.1.1'));
    });
  });

  group('ArpCacheParser Static Helpers & Parsing', () {
    test('isValidIpv4 validates strictly 4 octets in 0..255', () {
      expect(ArpCacheParser.isValidIpv4('192.168.1.1'), isTrue);
      expect(ArpCacheParser.isValidIpv4('0.0.0.0'), isTrue);
      expect(ArpCacheParser.isValidIpv4('255.255.255.255'), isTrue);
      expect(ArpCacheParser.isValidIpv4(' 10.0.0.1 '), isTrue);

      expect(ArpCacheParser.isValidIpv4(''), isFalse);
      expect(ArpCacheParser.isValidIpv4('192.168.1'), isFalse);
      expect(ArpCacheParser.isValidIpv4('192.168.1.256'), isFalse);
      expect(ArpCacheParser.isValidIpv4('192.168.-1.1'), isFalse);
      expect(ArpCacheParser.isValidIpv4('192.168.1.abc'), isFalse);
      expect(ArpCacheParser.isValidIpv4('1.2.3.4.5'), isFalse);
    });

    test('normalizeVariableHexMac handles BSD single-digit hex octets and standard formats', () {
      expect(
        ArpCacheParser.normalizeVariableHexMac('0:1a:2:3c:4:5e'),
        '00:1A:02:3C:04:5E',
      );
      expect(
        ArpCacheParser.normalizeVariableHexMac('00-50-56-aa-bb-cc'),
        '00:50:56:AA:BB:CC',
      );
      expect(
        ArpCacheParser.normalizeVariableHexMac('0011.2233.4455'),
        '00:11:22:33:44:55',
      );
    });

    test('isIgnoredBroadcastOrMulticast filters special addresses and supports subnet prefixLength', () {
      expect(
        ArpCacheParser.isIgnoredBroadcastOrMulticast('10.0.0.1', 'FF:FF:FF:FF:FF:FF'),
        isTrue,
      );
      expect(
        ArpCacheParser.isIgnoredBroadcastOrMulticast('10.0.0.1', '00:00:00:00:00:00'),
        isTrue,
      );
      expect(
        ArpCacheParser.isIgnoredBroadcastOrMulticast('10.0.0.1', '01:00:5E:00:00:16'),
        isTrue,
      );
      expect(
        ArpCacheParser.isIgnoredBroadcastOrMulticast('10.0.0.1', '33:33:00:00:00:01'),
        isTrue,
      );
      expect(
        ArpCacheParser.isIgnoredBroadcastOrMulticast('224.0.0.22', '00:11:22:33:44:55'),
        isTrue,
      );
      expect(
        ArpCacheParser.isIgnoredBroadcastOrMulticast('255.255.255.255', '00:11:22:33:44:55'),
        isTrue,
      );
      expect(
        ArpCacheParser.isIgnoredBroadcastOrMulticast('0.0.0.0', '00:11:22:33:44:55'),
        isTrue,
      );
      expect(
        ArpCacheParser.isIgnoredBroadcastOrMulticast('127.0.0.1', '00:11:22:33:44:55'),
        isTrue,
      );

      // Without prefixLength, valid hosts ending in .0 or .255 on /16 or /23 networks are NOT dropped
      expect(
        ArpCacheParser.isIgnoredBroadcastOrMulticast('169.254.3.0', '00:11:22:33:44:55'),
        isFalse,
      );
      expect(
        ArpCacheParser.isIgnoredBroadcastOrMulticast('10.0.1.255', '00:11:22:33:44:55'),
        isFalse,
      );
      expect(
        ArpCacheParser.isIgnoredBroadcastOrMulticast('10.0.0.50', '00:11:22:33:44:55'),
        isFalse,
      );

      // With prefixLength: 24, .0 and .255 ARE filtered as subnet network/broadcast
      expect(
        ArpCacheParser.isIgnoredBroadcastOrMulticast(
          '10.0.0.255',
          '00:11:22:33:44:55',
          prefixLength: 24,
        ),
        isTrue,
      );
      expect(
        ArpCacheParser.isIgnoredBroadcastOrMulticast(
          '10.0.0.0',
          '00:11:22:33:44:55',
          prefixLength: 24,
        ),
        isTrue,
      );

      // With prefixLength: 23, 10.0.0.255 and 10.0.1.0 are valid hosts; 10.0.0.0 and 10.0.1.255 are network/broadcast
      expect(
        ArpCacheParser.isIgnoredBroadcastOrMulticast(
          '10.0.0.255',
          '00:11:22:33:44:55',
          prefixLength: 23,
        ),
        isFalse,
      );
      expect(
        ArpCacheParser.isIgnoredBroadcastOrMulticast(
          '10.0.1.0',
          '00:11:22:33:44:55',
          prefixLength: 23,
        ),
        isFalse,
      );
      expect(
        ArpCacheParser.isIgnoredBroadcastOrMulticast(
          '10.0.1.255',
          '00:11:22:33:44:55',
          prefixLength: 23,
        ),
        isTrue,
      );

      // With prefixLength: 16, Dante/AES67 169.254.3.0 is valid, 169.254.255.255 is broadcast
      expect(
        ArpCacheParser.isIgnoredBroadcastOrMulticast(
          '169.254.3.0',
          '00:11:22:33:44:55',
          prefixLength: 16,
        ),
        isFalse,
      );
      expect(
        ArpCacheParser.isIgnoredBroadcastOrMulticast(
          '169.254.255.255',
          '00:11:22:33:44:55',
          prefixLength: 16,
        ),
        isTrue,
      );
    });

    test('extractFirstMacFromText extracts usable MACs and ignores incomplete/multicast', () {
      expect(ArpCacheParser.extractFirstMacFromText(''), isNull);
      expect(
        ArpCacheParser.extractFirstMacFromText('192.168.1.50 dev eth0 FAILED'),
        isNull,
      );
      expect(
        ArpCacheParser.extractFirstMacFromText('? (192.168.1.1) at 0:11:22:33:44:55 on en0'),
        '00:11:22:33:44:55',
      );
      expect(
        ArpCacheParser.extractFirstMacFromText('224.0.0.1 ff:ff:ff:ff:ff:ff 01:00:5e:00:00:01'),
        isNull,
      );
      expect(
        ArpCacheParser.extractFirstMacFromText(
          '224.0.0.1 01:00:5e:00:00:01',
          includeBroadcastAndMulticast: true,
        ),
        '01:00:5E:00:00:01',
      );
    });

    test('parse handles Windows English and localized interface headers', () {
      const sample = '''
Interface: 10.0.0.100 --- 0x5
  Internet Address      Physical Address      Type
  10.0.0.1              00-50-56-aa-bb-cc     dynamic
  10.0.0.2              00-50-56-aa-bb-cd     static
  224.0.0.22            01-00-5e-00-00-16     static
  10.0.0.255            ff-ff-ff-ff-ff-ff     static

Schnittstelle: 192.168.50.10 --- 0xe
  Internetadresse       Physische Adresse     Typ
  192.168.50.1          00-1b-54-11-22-33     dynamisch
  192.168.50.2          00-1b-54-11-22-44     permanent
''';

      final parsed = ArpCacheParser.parse(sample);
      expect(parsed.length, 4);

      expect(parsed[0].ipAddress, '10.0.0.1');
      expect(parsed[0].macAddress, '00:50:56:AA:BB:CC');
      expect(parsed[0].arpType, 'dynamic');
      expect(parsed[0].interfaceName, '10.0.0.100');

      expect(parsed[1].ipAddress, '10.0.0.2');
      expect(parsed[1].arpType, 'static');

      expect(parsed[2].ipAddress, '192.168.50.1');
      expect(parsed[2].arpType, 'dynamic');
      expect(parsed[2].interfaceName, '192.168.50.10');

      expect(parsed[3].ipAddress, '192.168.50.2');
      expect(parsed[3].arpType, 'static');

      final withMulticast = ArpCacheParser.parse(
        sample,
        includeBroadcastAndMulticast: true,
      );
      expect(withMulticast.length, 6);
    });

    test('parse handles macOS/BSD arp -an output including hostnames, single-digit octets, and permanent', () {
      const sample = '''
? (192.168.1.1) at 0:11:2:33:44:55 on en0 ifscope [ethernet]
switch.lan (192.168.1.2) at aa:bb:cc:dd:ee:ff on en1 ifscope permanent [ethernet]
? (192.168.1.20) at (incomplete) on en0 ifscope [ethernet]
''';

      final parsed = ArpCacheParser.parse(sample);
      expect(parsed.length, 2);
      expect(parsed[0].ipAddress, '192.168.1.1');
      expect(parsed[0].macAddress, '00:11:02:33:44:55');
      expect(parsed[0].arpType, 'dynamic');
      expect(parsed[0].interfaceName, 'en0');

      expect(parsed[1].ipAddress, '192.168.1.2');
      expect(parsed[1].macAddress, 'AA:BB:CC:DD:EE:FF');
      expect(parsed[1].arpType, 'static');
      expect(parsed[1].interfaceName, 'en1');
    });

    test('parse handles Linux ip neigh output including intermediate router flag', () {
      const sample = '''
10.101.1.1 dev enp1s0 lladdr 24:e5:0f:31:4b:73 router REACHABLE
10.101.1.20 lladdr 00:50:56:c0:00:08 STALE
10.101.1.30 dev wlan0 FAILED
10.101.1.31 dev wlan0 INCOMPLETE
''';

      final parsed = ArpCacheParser.parse(sample);
      expect(parsed.length, 2);

      expect(parsed[0].ipAddress, '10.101.1.1');
      expect(parsed[0].macAddress, '24:E5:0F:31:4B:73');
      expect(parsed[0].arpType, 'reachable');
      expect(parsed[0].interfaceName, 'enp1s0');

      expect(parsed[1].ipAddress, '10.101.1.20');
      expect(parsed[1].arpType, 'stale');
      expect(parsed[1].interfaceName, 'System ARP');
    });

    test('parseProcNetArp and parse handle /proc/net/arp tables', () {
      const procContent = '''
IP address       HW type     Flags       HW address            Mask     Device
192.168.1.1      0x1         0x2         00:1a:2b:3c:4d:5e     *        eth0
192.168.1.2      0x1         0x6         aa:bb:cc:dd:ee:ff     *        eth0
192.168.1.3      0x1         0x0         00:00:00:00:00:00     *        eth0
''';

      final fromProc = ArpCacheParser.parseProcNetArp(procContent);
      expect(fromProc.length, 2);
      expect(fromProc[0].arpType, 'dynamic');
      expect(fromProc[0].interfaceName, 'eth0');
      expect(fromProc[1].arpType, 'static');

      final map = ArpCacheParser.parseToMap(procContent);
      expect(map.keys, containsAll(['192.168.1.1', '192.168.1.2']));
      expect(map['192.168.1.1']?.macAddress, '00:1A:2B:3C:4D:5E');
    });
  });

  group('ArpCacheParser OS Execution (Injected)', () {
    test('Linux readSystemArpCache uses ip neigh, falls back to /proc/net/arp, then arp -an', () async {
      // 1. ip neigh succeeds
      final parser1 = ArpCacheParser(
        isLinux: true,
        isWindows: false,
        isMacOS: false,
        fileExists: (path) => path == '/usr/sbin/ip',
        processRunner: (exe, args) async {
          expect(exe, '/usr/sbin/ip');
          expect(args, ['neigh', 'show']);
          return ProcessResult(
            0,
            0,
            '192.168.1.1 dev eth0 lladdr 00:11:22:33:44:55 REACHABLE',
            '',
          );
        },
      );
      final map1 = await parser1.readSystemArpMap();
      expect(map1['192.168.1.1']?.macAddress, '00:11:22:33:44:55');

      // 2. ip neigh returns empty -> falls back to /proc/net/arp
      final parser2 = ArpCacheParser(
        isLinux: true,
        isWindows: false,
        isMacOS: false,
        fileExists: (_) => false,
        processRunner: (_, _) async => ProcessResult(0, 0, '', ''),
        fileReader: (path) async {
          expect(path, '/proc/net/arp');
          return 'IP address HW type Flags HW address Mask Device\n'
              '192.168.1.5 0x1 0x2 aa:bb:cc:dd:ee:ff * eth0';
        },
      );
      final list2 = await parser2.readSystemArpCache();
      expect(list2.length, 1);
      expect(list2.first.ipAddress, '192.168.1.5');

      // 3. ip neigh fails & /proc/net/arp empty -> falls back to arp -an
      final parser3 = ArpCacheParser(
        isLinux: true,
        isWindows: false,
        isMacOS: false,
        fileExists: (_) => false,
        fileReader: (_) async => null,
        processRunner: (exe, args) async {
          if (exe == 'ip') return ProcessResult(0, 1, '', 'err');
          expect(exe, 'arp');
          expect(args, ['-an']);
          return ProcessResult(
            0,
            0,
            '? (192.168.1.9) at 11:22:33:44:55:66 on eth0 [ether]',
            '',
          );
        },
      );
      final list3 = await parser3.readSystemArpCache();
      expect(list3.length, 1);
      expect(list3.first.ipAddress, '192.168.1.9');
    });

    test('Windows and macOS readSystemArpCache resolve paths and handle errors', () async {
      final winParser = ArpCacheParser(
        isLinux: false,
        isWindows: true,
        isMacOS: false,
        environment: const {'SystemRoot': r'C:\Windows'},
        fileExists: (path) => path == r'C:\Windows\System32\arp.exe',
        processRunner: (exe, args) async {
          expect(exe, r'C:\Windows\System32\arp.exe');
          expect(args, ['-a']);
          return ProcessResult(
            0,
            0,
            'Interface: 10.0.0.5 --- 0x2\n  10.0.0.1 00-11-22-33-44-55 dynamic',
            '',
          );
        },
      );
      final winEntries = await winParser.readSystemArpCache();
      expect(winEntries.length, 1);
      expect(winEntries.first.interfaceName, '10.0.0.5');

      final macFailingParser = ArpCacheParser(
        isLinux: false,
        isWindows: false,
        isMacOS: true,
        fileExists: (_) => false,
        processRunner: (_, _) async => throw const ProcessException('arp', []),
      );
      expect(await macFailingParser.readSystemArpCache(), isEmpty);
    });

    test('resolveMacForIp rejects invalid IPs, primes with ping, and parses MAC across OSes', () async {
      final commands = <String>[];
      final winParser = ArpCacheParser(
        isLinux: false,
        isWindows: true,
        isMacOS: false,
        environment: const {},
        fileExists: (_) => false,
        processRunner: (exe, args) async {
          commands.add('$exe ${args.join(' ')}');
          if (exe == 'arp') {
            return ProcessResult(0, 0, '  192.168.1.25   00-1a-2b-3c-4d-5e   dynamic', '');
          }
          return ProcessResult(0, 0, '', '');
        },
      );

      expect(await winParser.resolveMacForIp('not_an_ip'), isNull);
      expect(commands, isEmpty);

      final mac = await winParser.resolveMacForIp('192.168.1.25', pingTimeoutMs: 400);
      expect(mac, '00:1A:2B:3C:4D:5E');
      expect(commands, [
        'ping -n 1 -w 400 192.168.1.25',
        'arp -a 192.168.1.25',
      ]);

      final linuxCommands = <String>[];
      final linuxParser = ArpCacheParser(
        isLinux: true,
        isWindows: false,
        isMacOS: false,
        fileExists: (_) => false,
        fileReader: (_) async => '',
        processRunner: (exe, args) async {
          linuxCommands.add('$exe ${args.join(' ')}');
          if (exe == 'ip') {
            return ProcessResult(
              0,
              0,
              '10.0.0.5 dev eth0 lladdr 12:34:56:78:9a:bc REACHABLE',
              '',
            );
          }
          return ProcessResult(0, 0, '', '');
        },
      );
      expect(await linuxParser.resolveMacForIp('10.0.0.5'), '12:34:56:78:9A:BC');
      expect(linuxCommands, [
        'ping -c 1 -W 1 10.0.0.5',
        'ip neigh show 10.0.0.5',
      ]);

      final macOsParser = ArpCacheParser(
        isLinux: false,
        isWindows: false,
        isMacOS: true,
        fileExists: (_) => false,
        processRunner: (exe, args) async {
          if (exe == 'arp') {
            return ProcessResult(0, 0, '? (10.0.0.9) at 0:1:2:3:4:5 on en0', '');
          }
          return ProcessResult(0, 0, '', '');
        },
      );
      expect(
        await macOsParser.resolveMacForIp('10.0.0.9', primeWithPing: false),
        '00:01:02:03:04:05',
      );
    });

    test('default host ArpCacheParser runs safely without throwing', () async {
      final hostParser = ArpCacheParser();
      final entries = await hostParser.readSystemArpCache();
      expect(entries, isA<List<ArpCacheEntry>>());
      // Loopback 127.0.0.1 has no L2 ARP MAC; resolves safely to null without throwing
      final mac = await hostParser.resolveMacForIp(
        '127.0.0.1',
        primeWithPing: false,
      );
      expect(mac, isNull);
    });
  });
}
