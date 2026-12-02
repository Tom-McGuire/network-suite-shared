import 'dart:io';

import 'package:path/path.dart' as p;

import '../process/process_timeout_runner.dart';

/// Process execution hook for testing [CaptureBinaryLocator] without spawning OS processes.
typedef CaptureProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);

/// Filesystem path existence hook for unit tests.
typedef CapturePathExistsCheck = bool Function(String path);

/// Symlink resolution hook for unit tests.
typedef CaptureSymlinkResolver = String Function(String path);

/// Supported external packet-capture CLI utilities across the Network Suite.
enum CaptureTool {
  tshark('tshark', 'TShark (Wireshark CLI)'),
  dumpcap('dumpcap', 'Dumpcap (Wireshark Capture Engine)'),
  tcpdump('tcpdump', 'tcpdump');

  const CaptureTool(this.executableName, this.displayName);

  final String executableName;
  final String displayName;
}

/// Evaluated OS packet-capture privilege state for a [CaptureTool].
enum CapturePermissionState {
  granted,
  denied,
  missingBinary,
  unknown,
}

/// Discovered capture binary path and optional version metadata.
class CaptureBinaryInfo {
  const CaptureBinaryInfo({
    required this.tool,
    required this.path,
    this.version,
    this.isValid = true,
  });

  final CaptureTool tool;
  final String path;
  final String? version;
  final bool isValid;

  @override
  String toString() =>
      'CaptureBinaryInfo(tool: ${tool.executableName}, path: $path, version: $version, valid: $isValid)';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CaptureBinaryInfo &&
          runtimeType == other.runtimeType &&
          tool == other.tool &&
          path == other.path &&
          version == other.version &&
          isValid == other.isValid;

  @override
  int get hashCode => Object.hash(tool, path, version, isValid);
}

/// Diagnostic result describing whether the current user can capture packets
/// with [tool], along with OS-specific remediation guidance when denied.
class CapturePermissionResult {
  const CapturePermissionResult({
    required this.tool,
    required this.state,
    required this.summary,
    this.binaryPath,
    this.details,
    this.remediationCommand,
    this.remediationSteps = const [],
  });

  final CaptureTool tool;
  final String? binaryPath;
  final CapturePermissionState state;
  final String summary;
  final String? details;
  final String? remediationCommand;
  final List<String> remediationSteps;

  /// Whether packet capture privileges are confirmed available.
  bool get canCapture => state == CapturePermissionState.granted;

  @override
  String toString() =>
      'CapturePermissionResult(tool: ${tool.executableName}, state: $state, summary: $summary)';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CapturePermissionResult &&
          runtimeType == other.runtimeType &&
          tool == other.tool &&
          binaryPath == other.binaryPath &&
          state == other.state &&
          summary == other.summary &&
          details == other.details &&
          remediationCommand == other.remediationCommand &&
          _listEquals(remediationSteps, other.remediationSteps);

  @override
  int get hashCode => Object.hash(
    tool,
    binaryPath,
    state,
    summary,
    details,
    remediationCommand,
    Object.hashAll(remediationSteps),
  );

  static bool _listEquals(List<String> a, List<String> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// Cross-platform utility for locating external packet capture binaries
/// (`tshark`, `dumpcap`, `tcpdump`) and diagnosing OS capture privileges
/// (`setcap` / `wireshark` group on Linux, Npcap on Windows, ChmodBPF on macOS).
class CaptureBinaryLocator {
  CaptureBinaryLocator({
    CaptureProcessRunner? processRunner,
    CapturePathExistsCheck? fileExists,
    CapturePathExistsCheck? dirExists,
    CaptureSymlinkResolver? resolveSymlink,
    Duration processTimeout = defaultProcessTimeout,
    String? currentDirectory,
    Map<String, String>? environment,
    bool? isWindows,
    bool? isLinux,
    bool? isMacOS,
  }) : _processRunner =
           processRunner ??
           ((exe, args) =>
               runProcessWithTimeout(exe, args, timeout: processTimeout)),
       _fileExists = fileExists ?? _defaultFileExists,
       _dirExists = dirExists ?? _defaultDirExists,
       _resolveSymlink = resolveSymlink ?? _defaultResolveSymlink,
       _currentDirectory = currentDirectory ?? Directory.current.path,
       _environment = environment ?? Platform.environment,
       _isWindows = isWindows ?? Platform.isWindows,
       _isLinux = isLinux ?? Platform.isLinux,
       _isMacOS = isMacOS ?? Platform.isMacOS;

  final CaptureProcessRunner _processRunner;
  final CapturePathExistsCheck _fileExists;
  final CapturePathExistsCheck _dirExists;
  final CaptureSymlinkResolver _resolveSymlink;
  final String _currentDirectory;
  final Map<String, String> _environment;
  final bool _isWindows;
  final bool _isLinux;
  final bool _isMacOS;

  static bool _defaultFileExists(String path) => File(path).existsSync();
  static bool _defaultDirExists(String path) => Directory(path).existsSync();

  static String _defaultResolveSymlink(String path) {
    try {
      return File(path).resolveSymbolicLinksSync();
    } catch (_) {
      return path;
    }
  }

  /// Validates that [filePath] ends with the expected executable name for [tool].
  static bool isExpectedExecutableName(String filePath, CaptureTool tool) {
    final trimmed = filePath.trim();
    if (trimmed.isEmpty) return false;
    final ctx = trimmed.contains(r'\') ? p.windows : p.posix;
    final ext = ctx.extension(trimmed).toLowerCase();
    if (ext.isNotEmpty && ext != '.exe') return false;
    return ctx.basenameWithoutExtension(trimmed).toLowerCase() ==
        tool.executableName;
  }

  /// Returns `true` if [stderr] indicates an OS packet-capture permission failure.
  static bool isPermissionError(String stderr) {
    final lower = stderr.toLowerCase();
    return lower.contains('permission') ||
        lower.contains('not permitted') ||
        lower.contains('cap_net_raw') ||
        lower.contains('access is denied') ||
        lower.contains("you don't have permission") ||
        lower.contains('could not open device') ||
        lower.contains('/dev/bpf') ||
        lower.contains('npcap');
  }

  /// Evaluates `getcap` output to determine whether `cap_net_raw` is granted
  /// with both effective (`e`) and permitted (`p`) capability flags.
  static bool hasLinuxCaptureCapability(String getcapOutput) {
    for (final token in getcapOutput.toLowerCase().split(RegExp(r'\s+'))) {
      if (!token.contains('cap_net_raw')) continue;
      final opIdx = token.indexOf(RegExp(r'[=+]'));
      if (opIdx < 0) continue;
      final capsPart = token.substring(0, opIdx);
      final flagsPart = token.substring(opIdx + 1);
      final hasRawCap = capsPart
          .split(',')
          .any((cap) => cap.trim() == 'cap_net_raw');
      if (hasRawCap && flagsPart.contains('e') && flagsPart.contains('p')) {
        return true;
      }
    }
    return false;
  }

  /// Standard installation candidate paths for [tool] on the given OS.
  static List<String> candidatePathsFor(
    CaptureTool tool, {
    required bool isWindows,
    required bool isMacOS,
    Map<String, String>? environment,
  }) {
    final exe = tool.executableName;
    if (isWindows) {
      if (tool == CaptureTool.tcpdump) {
        return const [];
      }
      final progFiles = environment?['ProgramFiles'] ?? r'C:\Program Files';
      final progFilesX86 =
          environment?['ProgramFiles(x86)'] ?? r'C:\Program Files (x86)';
      return [
        '$progFiles\\Wireshark\\$exe.exe',
        '$progFilesX86\\Wireshark\\$exe.exe',
      ];
    }

    if (isMacOS) {
      return [
        '/opt/homebrew/bin/$exe',
        '/usr/local/bin/$exe',
        if (tool != CaptureTool.tcpdump)
          '/Applications/Wireshark.app/Contents/MacOS/$exe',
        '/usr/bin/$exe',
        '/usr/sbin/$exe',
      ];
    }

    // Linux & other POSIX
    return [
      '/usr/bin/$exe',
      '/usr/sbin/$exe',
      '/usr/local/bin/$exe',
      '/usr/local/sbin/$exe',
    ];
  }

  /// Extracts the first trimmed non-empty line from command output.
  static String? parseFirstNonEmptyLine(String rawOutput) {
    for (final rawLine in rawOutput.split(RegExp(r'[\r\n]+'))) {
      final line = rawLine.trim();
      if (line.isNotEmpty) return line;
    }
    return null;
  }

  /// Resolves the filesystem path to [tool], preferring [customPath] if valid,
  /// then standard OS install directories, then `where.exe`/`which`.
  Future<String?> findBinaryPath(
    CaptureTool tool, {
    String? customPath,
  }) async {
    if (customPath != null && customPath.trim().isNotEmpty) {
      final trimmed = customPath.trim();
      if (_fileExists(trimmed) && isExpectedExecutableName(trimmed, tool)) {
        return trimmed;
      }
    }

    final candidates = candidatePathsFor(
      tool,
      isWindows: _isWindows,
      isMacOS: _isMacOS,
      environment: _environment,
    );
    for (final candidate in candidates) {
      if (_fileExists(candidate) && isExpectedExecutableName(candidate, tool)) {
        return candidate;
      }
    }

    if (_isWindows) {
      try {
        var res = await _processRunner('where.exe', [
          '\$PATH:${tool.executableName}',
        ]);
        if (res.exitCode != 0 || res.stdout.toString().trim().isEmpty) {
          res = await _processRunner('where', [tool.executableName]);
        }
        if (res.exitCode == 0) {
          for (final rawLine in res.stdout.toString().split(RegExp(r'[\r\n]+'))) {
            final line = rawLine.trim();
            if (line.isEmpty) continue;
            if (_isInsideCurrentDirectory(line)) continue;
            if (_fileExists(line) && isExpectedExecutableName(line, tool)) {
              return line;
            }
          }
        }
      } catch (_) {}
    } else {
      try {
        final res = await _processRunner('which', [tool.executableName]);
        if (res.exitCode == 0) {
          for (final rawLine in res.stdout.toString().split(RegExp(r'[\r\n]+'))) {
            final line = rawLine.trim();
            if (line.isEmpty) continue;
            if (_fileExists(line) && isExpectedExecutableName(line, tool)) {
              return line;
            }
          }
        }
      } catch (_) {}
    }

    return null;
  }

  bool _isInsideCurrentDirectory(String candidatePath) {
    final cwd = _currentDirectory.trim();
    if (cwd.isEmpty) return false;
    final lowerCwd = cwd.toLowerCase();
    final lowerCandidate = candidatePath.toLowerCase();
    return lowerCandidate == lowerCwd ||
        lowerCandidate.startsWith('$lowerCwd\\') ||
        lowerCandidate.startsWith('$lowerCwd/');
  }

  /// Queries the version banner of [tool] at [binaryPath].
  Future<String?> getVersion(CaptureTool tool, String binaryPath) async {
    if (!_fileExists(binaryPath) ||
        !isExpectedExecutableName(binaryPath, tool)) {
      return null;
    }
    try {
      final args = tool == CaptureTool.tcpdump ? const ['--version'] : const ['-v'];
      final res = await _processRunner(binaryPath, args);
      if (res.exitCode == 0) {
        return parseFirstNonEmptyLine(res.stdout.toString()) ??
            parseFirstNonEmptyLine(res.stderr.toString());
      }
    } catch (_) {}
    return null;
  }

  /// Locates [tool] and optionally queries its version string.
  Future<CaptureBinaryInfo?> locateBinary(
    CaptureTool tool, {
    String? customPath,
    bool fetchVersion = false,
  }) async {
    final path = await findBinaryPath(tool, customPath: customPath);
    if (path == null) return null;
    final version = fetchVersion ? await getVersion(tool, path) : null;
    return CaptureBinaryInfo(
      tool: tool,
      path: path,
      version: version,
      isValid: true,
    );
  }

  /// Finds the highest-priority available capture binary according to
  /// [preferenceOrder] (defaults to `[dumpcap, tshark]` on Windows,
  /// `[tcpdump, dumpcap, tshark]` on Unix).
  Future<CaptureBinaryInfo?> findPreferredCaptureBinary({
    List<CaptureTool>? preferenceOrder,
    Map<CaptureTool, String>? customPaths,
    bool fetchVersion = false,
  }) async {
    final order =
        preferenceOrder ??
        (_isWindows
            ? const [CaptureTool.dumpcap, CaptureTool.tshark]
            : const [
                CaptureTool.tcpdump,
                CaptureTool.dumpcap,
                CaptureTool.tshark,
              ]);

    for (final tool in order) {
      final info = await locateBinary(
        tool,
        customPath: customPaths?[tool],
        fetchVersion: fetchVersion,
      );
      if (info != null) return info;
    }
    return null;
  }

  /// Discovers all available [CaptureTool] installations on the host.
  Future<Map<CaptureTool, CaptureBinaryInfo>> discoverAll({
    Map<CaptureTool, String>? customPaths,
    bool fetchVersion = false,
  }) async {
    final found = <CaptureTool, CaptureBinaryInfo>{};
    for (final tool in CaptureTool.values) {
      final info = await locateBinary(
        tool,
        customPath: customPaths?[tool],
        fetchVersion: fetchVersion,
      );
      if (info != null) {
        found[tool] = info;
      }
    }
    return found;
  }

  /// Checks whether the current OS user has sufficient permissions to perform
  /// live packet capture using [tool].
  Future<CapturePermissionResult> checkCapturePermissions(
    CaptureTool tool, {
    String? binaryPath,
    String? customPath,
  }) async {
    final resolvedPath =
        binaryPath ?? await findBinaryPath(tool, customPath: customPath);
    if (resolvedPath == null || resolvedPath.trim().isEmpty) {
      return _missingBinaryResult(tool);
    }

    if (_isWindows) {
      return _checkWindowsPermissions(tool, resolvedPath);
    }
    if (_isMacOS) {
      return _checkMacPermissions(tool, resolvedPath);
    }
    if (_isLinux) {
      return _checkLinuxPermissions(tool, resolvedPath);
    }

    return CapturePermissionResult(
      tool: tool,
      binaryPath: resolvedPath,
      state: CapturePermissionState.unknown,
      summary: 'Automatic packet capture permission checks are unsupported on this OS.',
      remediationSteps: const [
        'Grant packet capture privileges to tcpdump, dumpcap, or tshark for your user account.',
      ],
    );
  }

  CapturePermissionResult _missingBinaryResult(CaptureTool tool) {
    if (_isWindows) {
      return CapturePermissionResult(
        tool: tool,
        state: CapturePermissionState.missingBinary,
        summary: '${tool.displayName} is not installed.',
        remediationSteps: const [
          'Install Wireshark (includes dumpcap, tshark, and Npcap).',
          'Ensure "Install Npcap" is checked during Wireshark setup.',
        ],
      );
    }
    if (_isMacOS) {
      final pkg = tool == CaptureTool.tcpdump ? 'tcpdump' : 'wireshark';
      final cmd = 'brew install $pkg';
      return CapturePermissionResult(
        tool: tool,
        state: CapturePermissionState.missingBinary,
        summary: '${tool.displayName} was not found on PATH.',
        remediationCommand: cmd,
        remediationSteps: [
          'Install via Homebrew: $cmd',
          'Install ChmodBPF for non-root capture: brew install --cask wireshark-chmodbpf',
        ],
      );
    }

    final pkg = tool == CaptureTool.tcpdump ? 'tcpdump' : 'tshark';
    final cmd = 'sudo apt install -y $pkg';
    return CapturePermissionResult(
      tool: tool,
      state: CapturePermissionState.missingBinary,
      summary: '${tool.displayName} was not found on this system.',
      remediationCommand: cmd,
      remediationSteps: ['Install via package manager: $cmd'],
    );
  }

  Future<CapturePermissionResult> _checkLinuxPermissions(
    CaptureTool tool,
    String resolvedPath,
  ) async {
    if (await _isUnixRoot()) {
      return CapturePermissionResult(
        tool: tool,
        binaryPath: resolvedPath,
        state: CapturePermissionState.granted,
        summary: 'Running with root privileges (uid 0).',
      );
    }

    // TShark delegates raw socket capture to dumpcap when present.
    var targetPath = resolvedPath;
    if (tool == CaptureTool.tshark) {
      final dumpcapPath = await findBinaryPath(CaptureTool.dumpcap);
      if (dumpcapPath != null) {
        targetPath = dumpcapPath;
      }
    }
    final canonicalTarget = _resolveSymlink(targetPath);

    final getcapBin = _resolveLinuxTool('getcap', const [
      '/sbin/getcap',
      '/usr/sbin/getcap',
      '/usr/bin/getcap',
    ]);

    try {
      final capRes = await _processRunner(getcapBin, [canonicalTarget]);
      if (capRes.exitCode != 0) {
        final cmd = _linuxRemediationCommand(tool, canonicalTarget);
        return CapturePermissionResult(
          tool: tool,
          binaryPath: resolvedPath,
          state: CapturePermissionState.unknown,
          summary: 'Unable to query Linux capabilities for $canonicalTarget.',
          details: parseFirstNonEmptyLine(capRes.stderr.toString()),
          remediationCommand: cmd,
          remediationSteps: _linuxRemediationSteps(tool, canonicalTarget),
        );
      }

      final capOutput = capRes.stdout.toString().trim();
      if (!hasLinuxCaptureCapability(capOutput)) {
        final cmd = _linuxRemediationCommand(tool, canonicalTarget);
        return CapturePermissionResult(
          tool: tool,
          binaryPath: resolvedPath,
          state: CapturePermissionState.denied,
          summary:
              'Missing Linux capture capabilities (cap_net_raw) on $canonicalTarget.',
          details: capOutput.isEmpty ? 'getcap returned no capabilities' : capOutput,
          remediationCommand: cmd,
          remediationSteps: _linuxRemediationSteps(tool, canonicalTarget),
        );
      }

      // Check whether the binary is group-restricted (e.g. wireshark:750).
      final groupRestriction = await _checkLinuxGroupRestriction(
        tool,
        resolvedPath,
        canonicalTarget,
      );
      if (groupRestriction != null) {
        return groupRestriction;
      }

      return CapturePermissionResult(
        tool: tool,
        binaryPath: resolvedPath,
        state: CapturePermissionState.granted,
        summary: 'Capture capability cap_net_raw granted on $canonicalTarget.',
        details: capOutput,
      );
    } catch (e) {
      final cmd = _linuxRemediationCommand(tool, canonicalTarget);
      return CapturePermissionResult(
        tool: tool,
        binaryPath: resolvedPath,
        state: CapturePermissionState.unknown,
        summary: 'Could not verify Linux capabilities (getcap unavailable).',
        details: e.toString(),
        remediationCommand: cmd,
        remediationSteps: _linuxRemediationSteps(tool, canonicalTarget),
      );
    }
  }

  Future<CapturePermissionResult?> _checkLinuxGroupRestriction(
    CaptureTool tool,
    String resolvedPath,
    String canonicalTarget,
  ) async {
    try {
      final statRes = await _processRunner('stat', [
        '-c',
        '%G:%a',
        canonicalTarget,
      ]);
      if (statRes.exitCode != 0) return null;
      final parts = statRes.stdout.toString().trim().split(':');
      if (parts.length != 2) return null;
      final group = parts[0].trim();
      final modeStr = parts[1].trim();
      if (group.isEmpty || modeStr.isEmpty) return null;

      final otherDigit = int.tryParse(modeStr[modeStr.length - 1]);
      if (otherDigit == null || (otherDigit & 1) != 0) {
        return null; // World-executable
      }

      final idRes = await _processRunner('id', ['-Gn']);
      if (idRes.exitCode != 0) return null;
      final userGroups = idRes.stdout
          .toString()
          .trim()
          .split(RegExp(r'\s+'))
          .where((g) => g.isNotEmpty)
          .toSet();
      if (!userGroups.contains(group)) {
        final cmd = 'sudo usermod -aG $group \$USER';
        return CapturePermissionResult(
          tool: tool,
          binaryPath: resolvedPath,
          state: CapturePermissionState.denied,
          summary:
              'Execution of $canonicalTarget is restricted to group "$group".',
          details: 'Permissions $modeStr ($group), current groups: ${userGroups.join(', ')}',
          remediationCommand: cmd,
          remediationSteps: [
            'Add your user to the $group group: $cmd',
            'Log out and log back in (or run newgrp $group) to apply membership.',
          ],
        );
      }
    } catch (_) {}
    return null;
  }

  static String _shellQuote(String path) {
    final escaped = path.replaceAll("'", r"'\''");
    return "'$escaped'";
  }

  String _linuxRemediationCommand(CaptureTool tool, String targetPath) {
    if (tool == CaptureTool.tcpdump) {
      return 'sudo setcap cap_net_raw,cap_net_admin=eip ${_shellQuote(targetPath)}';
    }
    return 'sudo dpkg-reconfigure wireshark-common && sudo usermod -aG wireshark \$USER';
  }

  List<String> _linuxRemediationSteps(CaptureTool tool, String targetPath) {
    final quotedTarget = _shellQuote(targetPath);
    if (tool == CaptureTool.tcpdump) {
      return ['sudo setcap cap_net_raw,cap_net_admin=eip $quotedTarget'];
    }
    return [
      'sudo dpkg-reconfigure wireshark-common && sudo usermod -aG wireshark \$USER',
      'Or grant direct capability: sudo setcap cap_net_raw,cap_net_admin=eip $quotedTarget',
      'Log out and back in if group membership changed.',
    ];
  }

  Future<CapturePermissionResult> _checkWindowsPermissions(
    CaptureTool tool,
    String resolvedPath,
  ) async {
    final sysRoot = _environment['SystemRoot'] ?? r'C:\Windows';
    final hasNpcap =
        _fileExists('$sysRoot\\System32\\Npcap\\wpcap.dll') ||
        _fileExists('$sysRoot\\System32\\Npcap\\Packet.dll');
    final hasWinPcap = _fileExists('$sysRoot\\System32\\wpcap.dll');

    if (!hasNpcap && !hasWinPcap) {
      return CapturePermissionResult(
        tool: tool,
        binaryPath: resolvedPath,
        state: CapturePermissionState.denied,
        summary: 'Npcap packet capture driver is not installed.',
        remediationSteps: const [
          'Install Npcap (https://npcap.com/) or reinstall Wireshark with Npcap enabled.',
          'During Npcap setup, uncheck "Restrict Npcap driver access to Administrators only" for non-admin capture.',
        ],
      );
    }

    var npcapRunning = false;
    if (hasNpcap) {
      try {
        final scPath = '$sysRoot\\System32\\sc.exe';
        final scBin = _fileExists(scPath) ? scPath : 'sc';
        final res = await _processRunner(scBin, ['query', 'npcap']);
        final output = res.stdout.toString().toUpperCase();
        if (output.contains('STOPPED')) {
          return CapturePermissionResult(
            tool: tool,
            binaryPath: resolvedPath,
            state: CapturePermissionState.denied,
            summary: 'Npcap driver is installed but the npcap service is stopped.',
            remediationCommand: 'sc start npcap',
            remediationSteps: const [
              'Open an elevated Command Prompt and run: sc start npcap',
            ],
          );
        }
        if (output.contains('RUNNING')) {
          npcapRunning = true;
        }
      } catch (_) {}

      final adminOnly = await _isNpcapAdminOnly(sysRoot);
      if (adminOnly) {
        final elevated = await _isWindowsElevated(sysRoot);
        if (!elevated) {
          return CapturePermissionResult(
            tool: tool,
            binaryPath: resolvedPath,
            state: CapturePermissionState.denied,
            summary:
                'Npcap is configured for Administrators only and this process is not elevated.',
            details:
                r'Registry HKLM\SYSTEM\CurrentControlSet\Services\npcap\Parameters\AdminOnly is set to 1.',
            remediationSteps: const [
              'Run this application as Administrator, or',
              'Reinstall Npcap with "Restrict Npcap driver access to Administrators only" unchecked.',
            ],
          );
        }
      }
    }

    if (npcapRunning) {
      return CapturePermissionResult(
        tool: tool,
        binaryPath: resolvedPath,
        state: CapturePermissionState.granted,
        summary: 'Npcap driver is installed and running.',
      );
    }

    return CapturePermissionResult(
      tool: tool,
      binaryPath: resolvedPath,
      state: CapturePermissionState.granted,
      summary: hasNpcap
          ? 'Npcap driver libraries detected.'
          : 'WinPcap driver libraries detected.',
    );
  }

  Future<bool> _isNpcapAdminOnly(String sysRoot) async {
    try {
      final regPath = '$sysRoot\\System32\\reg.exe';
      final regBin = _fileExists(regPath) ? regPath : 'reg';
      final res = await _processRunner(regBin, const [
        'query',
        r'HKLM\SYSTEM\CurrentControlSet\Services\npcap\Parameters',
        '/v',
        'AdminOnly',
      ]);
      if (res.exitCode != 0) return false;
      return RegExp(
        r'AdminOnly\s+REG_DWORD\s+0x0*1\b',
        caseSensitive: false,
      ).hasMatch(res.stdout.toString());
    } catch (_) {
      return false;
    }
  }

  Future<bool> _isWindowsElevated(String sysRoot) async {
    try {
      final whoamiPath = '$sysRoot\\System32\\whoami.exe';
      final whoamiBin = _fileExists(whoamiPath) ? whoamiPath : 'whoami';
      final res = await _processRunner(whoamiBin, const ['/groups']);
      if (res.exitCode == 0) {
        final out = res.stdout.toString().toUpperCase();
        // High Mandatory Level (S-1-16-12288) or System Mandatory Level (S-1-16-16384)
        return out.contains('S-1-16-12288') || out.contains('S-1-16-16384');
      }
    } catch (_) {}

    try {
      final netPath = '$sysRoot\\System32\\net.exe';
      final netBin = _fileExists(netPath) ? netPath : 'net';
      final res = await _processRunner(netBin, const ['session']);
      return res.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  Future<CapturePermissionResult> _checkMacPermissions(
    CaptureTool tool,
    String resolvedPath,
  ) async {
    if (await _isUnixRoot()) {
      return CapturePermissionResult(
        tool: tool,
        binaryPath: resolvedPath,
        state: CapturePermissionState.granted,
        summary: 'Running with root privileges (uid 0).',
      );
    }

    var inAccessBpf = false;
    try {
      final res = await _processRunner('id', ['-Gn']);
      if (res.exitCode == 0) {
        final groups = res.stdout.toString().trim().split(RegExp(r'\s+'));
        inAccessBpf = groups.contains('access_bpf');
      }
    } catch (_) {}

    final hasChmodBpf = _dirExists(
      '/Library/Application Support/Wireshark/ChmodBPF',
    );
    if (inAccessBpf || hasChmodBpf) {
      return CapturePermissionResult(
        tool: tool,
        binaryPath: resolvedPath,
        state: CapturePermissionState.granted,
        summary: inAccessBpf
            ? 'User is a member of access_bpf.'
            : 'Wireshark ChmodBPF helper detected.',
      );
    }

    const cmd = 'brew install --cask wireshark-chmodbpf';
    return CapturePermissionResult(
      tool: tool,
      binaryPath: resolvedPath,
      state: CapturePermissionState.denied,
      summary: 'Non-root /dev/bpf capture permission (ChmodBPF) is not configured.',
      remediationCommand: cmd,
      remediationSteps: const [
        'Install ChmodBPF via Homebrew: $cmd',
        'Or run with elevated privileges.',
      ],
    );
  }

  Future<bool> _isUnixRoot() async {
    try {
      final res = await _processRunner('id', ['-u']);
      return res.exitCode == 0 && res.stdout.toString().trim() == '0';
    } catch (_) {
      return false;
    }
  }

  String _resolveLinuxTool(String name, List<String> candidates) {
    for (final candidate in candidates) {
      if (_fileExists(candidate)) return candidate;
    }
    return name;
  }
}
