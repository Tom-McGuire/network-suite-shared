import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:network_suite_shared/network_suite_shared.dart';

void main() {
  group('CaptureBinaryLocator Static Helpers & Models', () {
    test('isExpectedExecutableName validates tool names on Windows and POSIX paths', () {
      expect(
        CaptureBinaryLocator.isExpectedExecutableName(
          '/usr/bin/tshark',
          CaptureTool.tshark,
        ),
        isTrue,
      );
      expect(
        CaptureBinaryLocator.isExpectedExecutableName(
          r'C:\Program Files\Wireshark\tshark.exe',
          CaptureTool.tshark,
        ),
        isTrue,
      );
      expect(
        CaptureBinaryLocator.isExpectedExecutableName(
          r'C:\Program Files\Wireshark\dumpcap.exe',
          CaptureTool.dumpcap,
        ),
        isTrue,
      );
      expect(
        CaptureBinaryLocator.isExpectedExecutableName(
          '/usr/sbin/tcpdump',
          CaptureTool.tcpdump,
        ),
        isTrue,
      );

      expect(
        CaptureBinaryLocator.isExpectedExecutableName('', CaptureTool.tshark),
        isFalse,
      );
      expect(
        CaptureBinaryLocator.isExpectedExecutableName(
          '/usr/bin/malicious.sh',
          CaptureTool.tshark,
        ),
        isFalse,
      );
      expect(
        CaptureBinaryLocator.isExpectedExecutableName(
          r'C:\temp\tshark.bat',
          CaptureTool.tshark,
        ),
        isFalse,
      );
    });

    test('isPermissionError matches Linux, macOS, and Windows capture denials', () {
      expect(
        CaptureBinaryLocator.isPermissionError('tcpdump: eth0: You don\'t have permission'),
        isTrue,
      );
      expect(
        CaptureBinaryLocator.isPermissionError('Operation not permitted'),
        isTrue,
      );
      expect(
        CaptureBinaryLocator.isPermissionError('Need CAP_NET_RAW privilege'),
        isTrue,
      );
      expect(
        CaptureBinaryLocator.isPermissionError('Access is denied.'),
        isTrue,
      );
      expect(
        CaptureBinaryLocator.isPermissionError('Could not open device /dev/bpf0'),
        isTrue,
      );
      expect(
        CaptureBinaryLocator.isPermissionError('Npcap driver is not running'),
        isTrue,
      );
      expect(
        CaptureBinaryLocator.isPermissionError('Capture completed: 42 packets'),
        isFalse,
      );
    });

    test('hasLinuxCaptureCapability parses getcap capability clauses accurately', () {
      expect(
        CaptureBinaryLocator.hasLinuxCaptureCapability(
          '/usr/bin/dumpcap cap_net_admin,cap_net_raw=eip',
        ),
        isTrue,
      );
      expect(
        CaptureBinaryLocator.hasLinuxCaptureCapability(
          '/usr/sbin/tcpdump = cap_net_raw,cap_net_admin+ep',
        ),
        isTrue,
      );
      expect(
        CaptureBinaryLocator.hasLinuxCaptureCapability(
          '/usr/sbin/tcpdump cap_net_raw=ep',
        ),
        isTrue,
      );

      expect(CaptureBinaryLocator.hasLinuxCaptureCapability(''), isFalse);
      expect(
        CaptureBinaryLocator.hasLinuxCaptureCapability(
          '/usr/sbin/tcpdump cap_net_raw=i',
        ),
        isFalse,
      );
      expect(
        CaptureBinaryLocator.hasLinuxCaptureCapability(
          '/usr/sbin/tcpdump cap_net_admin=ep cap_net_raw=i',
        ),
        isFalse,
      );
    });

    test('candidatePathsFor returns OS-specific candidate paths', () {
      final winTshark = CaptureBinaryLocator.candidatePathsFor(
        CaptureTool.tshark,
        isWindows: true,
        isMacOS: false,
      );
      expect(winTshark, contains(r'C:\Program Files\Wireshark\tshark.exe'));
      expect(
        CaptureBinaryLocator.candidatePathsFor(
          CaptureTool.tcpdump,
          isWindows: true,
          isMacOS: false,
        ),
        isEmpty,
      );

      final macDumpcap = CaptureBinaryLocator.candidatePathsFor(
        CaptureTool.dumpcap,
        isWindows: false,
        isMacOS: true,
      );
      expect(
        macDumpcap,
        contains('/Applications/Wireshark.app/Contents/MacOS/dumpcap'),
      );

      final linuxTcpdump = CaptureBinaryLocator.candidatePathsFor(
        CaptureTool.tcpdump,
        isWindows: false,
        isMacOS: false,
      );
      expect(linuxTcpdump, contains('/usr/bin/tcpdump'));
      expect(linuxTcpdump, contains('/usr/sbin/tcpdump'));
    });

    test('CaptureBinaryInfo and CapturePermissionResult equality, hashCode, and toString', () {
      const b1 = CaptureBinaryInfo(
        tool: CaptureTool.tshark,
        path: '/usr/bin/tshark',
        version: '4.2.0',
      );
      const b2 = CaptureBinaryInfo(
        tool: CaptureTool.tshark,
        path: '/usr/bin/tshark',
        version: '4.2.0',
      );
      expect(b1, equals(b2));
      expect(b1.hashCode, equals(b2.hashCode));
      expect(b1.toString(), contains('tshark'));
      expect(
        b1,
        isNot(
          equals(
            const CaptureBinaryInfo(
              tool: CaptureTool.tshark,
              path: '/usr/local/bin/tshark',
              version: '4.2.0',
            ),
          ),
        ),
      );

      const p1 = CapturePermissionResult(
        tool: CaptureTool.tcpdump,
        binaryPath: '/usr/sbin/tcpdump',
        state: CapturePermissionState.granted,
        summary: 'ok',
        remediationSteps: ['step1'],
      );
      const p2 = CapturePermissionResult(
        tool: CaptureTool.tcpdump,
        binaryPath: '/usr/sbin/tcpdump',
        state: CapturePermissionState.granted,
        summary: 'ok',
        remediationSteps: ['step1'],
      );
      const p3 = CapturePermissionResult(
        tool: CaptureTool.tcpdump,
        binaryPath: '/usr/sbin/tcpdump',
        state: CapturePermissionState.granted,
        summary: 'ok',
        remediationSteps: ['step2'],
      );
      const p4 = CapturePermissionResult(
        tool: CaptureTool.tcpdump,
        binaryPath: '/usr/sbin/tcpdump',
        state: CapturePermissionState.granted,
        summary: 'ok',
        remediationSteps: ['step1', 'step2'],
      );
      expect(p1.canCapture, isTrue);
      expect(p1, equals(p2));
      expect(p1.hashCode, equals(p2.hashCode));
      expect(p1, isNot(equals(p3)));
      expect(p1, isNot(equals(p4)));
      expect(p1.toString(), contains('tcpdump'));
    });
  });

  group('CaptureBinaryLocator Discovery & Versioning (Injected)', () {
    test('findBinaryPath prioritizes customPath, then standard paths, then PATH lookup', () async {
      final locator = CaptureBinaryLocator(
        isLinux: true,
        isWindows: false,
        isMacOS: false,
        fileExists: (path) =>
            path == '/custom/tshark' ||
            path == '/usr/bin/dumpcap' ||
            path == '/opt/custom/bin/tcpdump',
        processRunner: (exe, args) async {
          if (exe == 'which' && args.first == 'tcpdump') {
            return ProcessResult(0, 0, '/opt/custom/bin/tcpdump\n', '');
          }
          if (exe == '/custom/tshark' && args.contains('-v')) {
            return ProcessResult(0, 0, 'TShark (Wireshark) 4.2.4\n', '');
          }
          if (exe == '/opt/custom/bin/tcpdump' && args.contains('--version')) {
            return ProcessResult(0, 0, '', 'tcpdump version 4.99.4\n');
          }
          return ProcessResult(0, 1, '', '');
        },
      );

      // Valid custom path wins
      expect(
        await locator.findBinaryPath(
          CaptureTool.tshark,
          customPath: '/custom/tshark',
        ),
        '/custom/tshark',
      );
      // Invalid custom name falls back cleanly
      expect(
        await locator.findBinaryPath(
          CaptureTool.dumpcap,
          customPath: '/custom/not_dumpcap',
        ),
        '/usr/bin/dumpcap',
      );
      // Standard miss -> `which` lookup
      expect(
        await locator.findBinaryPath(CaptureTool.tcpdump),
        '/opt/custom/bin/tcpdump',
      );

      final all = await locator.discoverAll(
        customPaths: {CaptureTool.tshark: '/custom/tshark'},
        fetchVersion: true,
      );
      expect(all[CaptureTool.tshark]?.version, 'TShark (Wireshark) 4.2.4');
      expect(all[CaptureTool.tcpdump]?.version, 'tcpdump version 4.99.4');
      expect(all[CaptureTool.dumpcap]?.version, isNull);

      final preferred = await locator.findPreferredCaptureBinary(fetchVersion: true);
      expect(preferred?.tool, CaptureTool.tcpdump);
    });

    test('Windows findBinaryPath avoids CWD binary hijacking during where lookup', () async {
      const cwd = r'C:\Users\alice\Downloads';
      const hijacked = r'C:\Users\alice\Downloads\tshark.exe';
      const legitimate = r'D:\Tools\Wireshark\tshark.exe';

      final locator = CaptureBinaryLocator(
        isWindows: true,
        isLinux: false,
        isMacOS: false,
        currentDirectory: cwd,
        environment: const {},
        fileExists: (path) => path == hijacked || path == legitimate,
        processRunner: (exe, args) async {
          if (exe == 'where.exe') {
            return ProcessResult(0, 0, '$hijacked\r\n$legitimate\r\n', '');
          }
          return ProcessResult(0, 1, '', '');
        },
      );

      expect(await locator.findBinaryPath(CaptureTool.tshark), legitimate);
      expect(
        await locator.findPreferredCaptureBinary(),
        isNotNull,
      );
    });
  });

  group('CaptureBinaryLocator Permission Diagnostics (Injected)', () {
    test('returns missingBinary when binary is not installed on any OS', () async {
      for (final config in [
        (win: false, linux: true, mac: false, cmd: 'sudo apt install -y tshark'),
        (win: false, linux: false, mac: true, cmd: 'brew install wireshark'),
        (win: true, linux: false, mac: false, cmd: null),
      ]) {
        final locator = CaptureBinaryLocator(
          isWindows: config.win,
          isLinux: config.linux,
          isMacOS: config.mac,
          fileExists: (_) => false,
          processRunner: (_, _) async => ProcessResult(0, 1, '', ''),
        );
        final res = await locator.checkCapturePermissions(CaptureTool.tshark);
        expect(res.state, CapturePermissionState.missingBinary);
        expect(res.canCapture, isFalse);
        expect(res.remediationCommand, config.cmd);
      }
    });

    test('Linux permission checks handle root, setcap granted, group restriction, missing cap, and unknown', () async {
      // 1. Root user
      final rootLocator = CaptureBinaryLocator(
        isLinux: true,
        isWindows: false,
        isMacOS: false,
        fileExists: (p) => p == '/usr/sbin/tcpdump',
        processRunner: (exe, args) async {
          if (exe == 'id' && args.contains('-u')) {
            return ProcessResult(0, 0, '0\n', '');
          }
          return ProcessResult(0, 1, '', '');
        },
      );
      final rootRes = await rootLocator.checkCapturePermissions(CaptureTool.tcpdump);
      expect(rootRes.canCapture, isTrue);

      // 2. TShark delegates capability check to symlink-resolved dumpcap + user in wireshark group
      final tsharkGranted = CaptureBinaryLocator(
        isLinux: true,
        isWindows: false,
        isMacOS: false,
        fileExists: (p) =>
            p == '/usr/bin/tshark' ||
            p == '/usr/bin/dumpcap' ||
            p == '/usr/sbin/getcap',
        resolveSymlink: (p) => p == '/usr/bin/dumpcap' ? '/usr/bin/dumpcap.real' : p,
        processRunner: (exe, args) async {
          if (exe == 'id' && args.contains('-u')) return ProcessResult(0, 0, '1000\n', '');
          if (exe == '/usr/sbin/getcap') {
            expect(args, ['/usr/bin/dumpcap.real']);
            return ProcessResult(
              0,
              0,
              '/usr/bin/dumpcap.real cap_net_admin,cap_net_raw=eip\n',
              '',
            );
          }
          if (exe == 'stat') return ProcessResult(0, 0, 'wireshark:750\n', '');
          if (exe == 'id' && args.contains('-Gn')) {
            return ProcessResult(0, 0, 'alice wireshark sudo\n', '');
          }
          return ProcessResult(0, 1, '', '');
        },
      );
      final tsharkRes = await tsharkGranted.checkCapturePermissions(CaptureTool.tshark);
      expect(tsharkRes.state, CapturePermissionState.granted);

      // 3. Group restriction when user is NOT a member of wireshark
      final missingGroup = CaptureBinaryLocator(
        isLinux: true,
        isWindows: false,
        isMacOS: false,
        fileExists: (p) => p == '/usr/bin/dumpcap' || p == '/sbin/getcap',
        resolveSymlink: (p) => p,
        processRunner: (exe, args) async {
          if (exe == 'id' && args.contains('-u')) return ProcessResult(0, 0, '1000\n', '');
          if (exe == '/sbin/getcap') {
            return ProcessResult(0, 0, '/usr/bin/dumpcap cap_net_raw=eip\n', '');
          }
          if (exe == 'stat') return ProcessResult(0, 0, 'wireshark:750\n', '');
          if (exe == 'id' && args.contains('-Gn')) return ProcessResult(0, 0, 'alice\n', '');
          return ProcessResult(0, 1, '', '');
        },
      );
      final groupDenied = await missingGroup.checkCapturePermissions(CaptureTool.dumpcap);
      expect(groupDenied.state, CapturePermissionState.denied);
      expect(groupDenied.remediationCommand, contains('usermod -aG wireshark'));

      // 4. Missing cap_net_raw on tcpdump -> denied with setcap
      final missingCap = CaptureBinaryLocator(
        isLinux: true,
        isWindows: false,
        isMacOS: false,
        fileExists: (p) => p == '/usr/sbin/tcpdump' || p == '/usr/sbin/getcap',
        resolveSymlink: (p) => p,
        processRunner: (exe, args) async {
          if (exe == 'id' && args.contains('-u')) return ProcessResult(0, 0, '1000\n', '');
          if (exe == '/usr/sbin/getcap') return ProcessResult(0, 0, '', '');
          return ProcessResult(0, 1, '', '');
        },
      );
      final capDenied = await missingCap.checkCapturePermissions(CaptureTool.tcpdump);
      expect(capDenied.state, CapturePermissionState.denied);
      expect(
        capDenied.remediationCommand,
        "sudo setcap cap_net_raw,cap_net_admin=eip '/usr/sbin/tcpdump'",
      );

      // 4b. Path containing spaces is safely shell-quoted
      final spacedPath = CaptureBinaryLocator(
        isLinux: true,
        isWindows: false,
        isMacOS: false,
        fileExists: (p) => p == '/opt/My Tools/tcpdump' || p == '/usr/sbin/getcap',
        resolveSymlink: (p) => p,
        processRunner: (exe, args) async {
          if (exe == 'id' && args.contains('-u')) return ProcessResult(0, 0, '1000\n', '');
          if (exe == '/usr/sbin/getcap') return ProcessResult(0, 0, '', '');
          return ProcessResult(0, 1, '', '');
        },
      );
      final spacedDenied = await spacedPath.checkCapturePermissions(
        CaptureTool.tcpdump,
        binaryPath: '/opt/My Tools/tcpdump',
      );
      expect(spacedDenied.state, CapturePermissionState.denied);
      expect(
        spacedDenied.remediationCommand,
        "sudo setcap cap_net_raw,cap_net_admin=eip '/opt/My Tools/tcpdump'",
      );

      // 5. getcap exits non-zero -> unknown + tshark remediation steps
      final nonZeroGetcap = CaptureBinaryLocator(
        isLinux: true,
        isWindows: false,
        isMacOS: false,
        fileExists: (p) => p == '/usr/bin/tshark' || p == '/usr/sbin/getcap',
        resolveSymlink: (p) => p,
        processRunner: (exe, args) async {
          if (exe == 'id' && args.contains('-u')) return ProcessResult(0, 0, '1000\n', '');
          return ProcessResult(0, 1, '', 'getcap error');
        },
      );
      final nonZeroRes = await nonZeroGetcap.checkCapturePermissions(CaptureTool.tshark);
      expect(nonZeroRes.state, CapturePermissionState.unknown);
      expect(nonZeroRes.remediationCommand, contains('dpkg-reconfigure wireshark-common'));
      expect(nonZeroRes.remediationSteps.length, 3);

      // 6. getcap throws -> unknown
      final noGetcap = CaptureBinaryLocator(
        isLinux: true,
        isWindows: false,
        isMacOS: false,
        fileExists: (p) => p == '/usr/sbin/tcpdump',
        resolveSymlink: (p) => p,
        processRunner: (exe, args) async {
          if (exe == 'id' && args.contains('-u')) return ProcessResult(0, 0, '1000\n', '');
          throw const ProcessException('getcap', []);
        },
      );
      final unknownRes = await noGetcap.checkCapturePermissions(CaptureTool.tcpdump);
      expect(unknownRes.state, CapturePermissionState.unknown);
    });

    test('Windows permission checks validate Npcap DLLs and sc query npcap state', () async {
      // 1. Missing Npcap/WinPcap
      final missingDriver = CaptureBinaryLocator(
        isWindows: true,
        isLinux: false,
        isMacOS: false,
        environment: const {'SystemRoot': r'C:\Windows'},
        fileExists: (p) => p == r'C:\Program Files\Wireshark\dumpcap.exe',
      );
      final missingRes = await missingDriver.checkCapturePermissions(CaptureTool.dumpcap);
      expect(missingRes.state, CapturePermissionState.denied);
      expect(missingRes.summary, contains('Npcap'));

      // 2. Npcap stopped
      final stoppedDriver = CaptureBinaryLocator(
        isWindows: true,
        isLinux: false,
        isMacOS: false,
        environment: const {'SystemRoot': r'C:\Windows'},
        fileExists: (p) =>
            p == r'C:\Program Files\Wireshark\dumpcap.exe' ||
            p == r'C:\Windows\System32\Npcap\wpcap.dll' ||
            p == r'C:\Windows\System32\sc.exe',
        processRunner: (exe, args) async {
          expect(exe, r'C:\Windows\System32\sc.exe');
          return ProcessResult(0, 0, 'STATE              : 1  STOPPED\r\n', '');
        },
      );
      final stoppedRes = await stoppedDriver.checkCapturePermissions(CaptureTool.dumpcap);
      expect(stoppedRes.state, CapturePermissionState.denied);
      expect(stoppedRes.remediationCommand, 'sc start npcap');

      // 3. Npcap running
      final runningDriver = CaptureBinaryLocator(
        isWindows: true,
        isLinux: false,
        isMacOS: false,
        environment: const {'SystemRoot': r'C:\Windows'},
        fileExists: (p) =>
            p == r'C:\Program Files\Wireshark\dumpcap.exe' ||
            p == r'C:\Windows\System32\Npcap\Packet.dll',
        processRunner: (exe, args) async =>
            ProcessResult(0, 0, 'STATE              : 4  RUNNING\r\n', ''),
      );
      final runningRes = await runningDriver.checkCapturePermissions(CaptureTool.dumpcap);
      expect(runningRes.canCapture, isTrue);

      // 4. Legacy WinPcap DLL detected
      final winPcapDriver = CaptureBinaryLocator(
        isWindows: true,
        isLinux: false,
        isMacOS: false,
        environment: const {'SystemRoot': r'C:\Windows'},
        fileExists: (p) =>
            p == r'C:\Program Files\Wireshark\dumpcap.exe' ||
            p == r'C:\Windows\System32\wpcap.dll',
      );
      final winPcapRes = await winPcapDriver.checkCapturePermissions(CaptureTool.dumpcap);
      expect(winPcapRes.canCapture, isTrue);
      expect(winPcapRes.summary, contains('WinPcap'));

      // 5. Npcap AdminOnly=1 while non-elevated -> denied with remediation
      final adminOnlyNonElevated = CaptureBinaryLocator(
        isWindows: true,
        isLinux: false,
        isMacOS: false,
        environment: const {'SystemRoot': r'C:\Windows'},
        fileExists: (p) =>
            p == r'C:\Program Files\Wireshark\dumpcap.exe' ||
            p == r'C:\Windows\System32\Npcap\wpcap.dll' ||
            p == r'C:\Windows\System32\sc.exe' ||
            p == r'C:\Windows\System32\reg.exe' ||
            p == r'C:\Windows\System32\whoami.exe',
        processRunner: (exe, args) async {
          if (exe.endsWith('sc.exe')) {
            return ProcessResult(0, 0, 'STATE              : 4  RUNNING\r\n', '');
          }
          if (exe.endsWith('reg.exe')) {
            return ProcessResult(
              0,
              0,
              '\r\nHKEY_LOCAL_MACHINE\\SYSTEM\\CurrentControlSet\\Services\\npcap\\Parameters\r\n'
              '    AdminOnly    REG_DWORD    0x1\r\n',
              '',
            );
          }
          if (exe.endsWith('whoami.exe')) {
            return ProcessResult(0, 0, 'Mandatory Label\\Medium Mandatory Level  S-1-16-8192\r\n', '');
          }
          return ProcessResult(0, 1, '', '');
        },
      );
      final adminDeniedRes = await adminOnlyNonElevated.checkCapturePermissions(
        CaptureTool.dumpcap,
      );
      expect(adminDeniedRes.state, CapturePermissionState.denied);
      expect(adminDeniedRes.summary, contains('Administrators only'));
      expect(adminDeniedRes.remediationSteps, isNotEmpty);

      // 6. Npcap AdminOnly=1 while elevated (High Mandatory Level) -> granted
      final adminOnlyElevated = CaptureBinaryLocator(
        isWindows: true,
        isLinux: false,
        isMacOS: false,
        environment: const {'SystemRoot': r'C:\Windows'},
        fileExists: (p) =>
            p == r'C:\Program Files\Wireshark\dumpcap.exe' ||
            p == r'C:\Windows\System32\Npcap\wpcap.dll' ||
            p == r'C:\Windows\System32\sc.exe' ||
            p == r'C:\Windows\System32\reg.exe' ||
            p == r'C:\Windows\System32\whoami.exe',
        processRunner: (exe, args) async {
          if (exe.endsWith('sc.exe')) {
            return ProcessResult(0, 0, 'STATE              : 4  RUNNING\r\n', '');
          }
          if (exe.endsWith('reg.exe')) {
            return ProcessResult(
              0,
              0,
              '    AdminOnly    REG_DWORD    0x1\r\n',
              '',
            );
          }
          if (exe.endsWith('whoami.exe')) {
            return ProcessResult(0, 0, 'Mandatory Label\\High Mandatory Level  S-1-16-12288\r\n', '');
          }
          return ProcessResult(0, 1, '', '');
        },
      );
      final adminGrantedRes = await adminOnlyElevated.checkCapturePermissions(
        CaptureTool.dumpcap,
      );
      expect(adminGrantedRes.canCapture, isTrue);
    });

    test('macOS permission checks validate ChmodBPF, access_bpf, and fallback OS', () async {
      // 1. access_bpf member -> granted
      final macGranted = CaptureBinaryLocator(
        isWindows: false,
        isLinux: false,
        isMacOS: true,
        fileExists: (p) => p == '/opt/homebrew/bin/tshark',
        dirExists: (_) => false,
        processRunner: (exe, args) async {
          if (exe == 'id' && args.contains('-u')) return ProcessResult(0, 0, '501\n', '');
          if (exe == 'id' && args.contains('-Gn')) {
            return ProcessResult(0, 0, 'staff access_bpf\n', '');
          }
          return ProcessResult(0, 1, '', '');
        },
      );
      expect(
        (await macGranted.checkCapturePermissions(CaptureTool.tshark)).canCapture,
        isTrue,
      );

      // 2. No ChmodBPF & no access_bpf -> denied
      final macDenied = CaptureBinaryLocator(
        isWindows: false,
        isLinux: false,
        isMacOS: true,
        fileExists: (p) => p == '/opt/homebrew/bin/tshark',
        dirExists: (_) => false,
        processRunner: (exe, args) async {
          if (exe == 'id' && args.contains('-u')) return ProcessResult(0, 0, '501\n', '');
          if (exe == 'id' && args.contains('-Gn')) return ProcessResult(0, 0, 'staff\n', '');
          return ProcessResult(0, 1, '', '');
        },
      );
      final macRes = await macDenied.checkCapturePermissions(CaptureTool.tshark);
      expect(macRes.state, CapturePermissionState.denied);
      expect(macRes.remediationCommand, 'brew install --cask wireshark-chmodbpf');

      // 3. macOS root -> granted
      final macRoot = CaptureBinaryLocator(
        isWindows: false,
        isLinux: false,
        isMacOS: true,
        fileExists: (p) => p == '/opt/homebrew/bin/tshark',
        processRunner: (exe, args) async {
          if (exe == 'id' && args.contains('-u')) return ProcessResult(0, 0, '0\n', '');
          return ProcessResult(0, 1, '', '');
        },
      );
      expect((await macRoot.checkCapturePermissions(CaptureTool.tshark)).canCapture, isTrue);

      // 4. Unsupported / generic OS
      final otherOs = CaptureBinaryLocator(
        isWindows: false,
        isLinux: false,
        isMacOS: false,
        fileExists: (p) => p == '/usr/bin/tcpdump',
      );
      final otherRes = await otherOs.checkCapturePermissions(CaptureTool.tcpdump);
      expect(otherRes.state, CapturePermissionState.unknown);

      // 5. Default host locator runs safely without throwing
      final hostLocator = CaptureBinaryLocator();
      final discovered = await hostLocator.discoverAll();
      expect(discovered, isA<Map<CaptureTool, CaptureBinaryInfo>>());
      if (discovered.isNotEmpty) {
        final firstTool = discovered.keys.first;
        final perm = await hostLocator.checkCapturePermissions(firstTool);
        expect(perm.tool, firstTool);
      }
    });
  });
}
