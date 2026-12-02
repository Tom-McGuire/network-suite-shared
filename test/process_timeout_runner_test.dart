import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:network_suite_shared/src/process/process_timeout_runner.dart';

void main() {
  group('runProcessWithTimeout', () {
    test('returns stdout and exitCode 0 for fast commands', () async {
      final result = Platform.isWindows
          ? await runProcessWithTimeout('cmd', const ['/c', 'echo', 'hello'])
          : await runProcessWithTimeout('echo', const ['hello']);
      expect(result.exitCode, 0);
      expect(result.stdout.toString().trim(), 'hello');
    });

    test('kills hung processes when timeout expires and returns exitCode -1', () async {
      final sw = Stopwatch()..start();
      final result = Platform.isWindows
          ? await runProcessWithTimeout(
              'ping',
              const ['-n', '10', '127.0.0.1'],
              timeout: const Duration(milliseconds: 150),
            )
          : await runProcessWithTimeout(
              'sleep',
              const ['10'],
              timeout: const Duration(milliseconds: 150),
            );
      sw.stop();

      expect(result.exitCode, -1);
      expect(result.stderr.toString(), contains('timed out'));
      expect(sw.elapsedMilliseconds, lessThan(2000));
    });
  });
}
