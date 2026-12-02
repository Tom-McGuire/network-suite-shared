import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Default timeout applied to OS diagnostic helper commands.
const Duration defaultProcessTimeout = Duration(seconds: 5);

/// Starts [executable] with [arguments] and waits up to [timeout] for exit.
///
/// If the process exceeds [timeout], it is killed so no orphaned/zombie child
/// process remains, and a failed [ProcessResult] with exit code `-1` is
/// returned.
Future<ProcessResult> runProcessWithTimeout(
  String executable,
  List<String> arguments, {
  Duration timeout = defaultProcessTimeout,
}) async {
  final process = await Process.start(executable, arguments);
  final stdoutFuture = process.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .join();
  final stderrFuture = process.stderr
      .transform(const Utf8Decoder(allowMalformed: true))
      .join();

  var timedOut = false;
  final exitCode = await process.exitCode.timeout(
    timeout,
    onTimeout: () {
      timedOut = true;
      process.kill(
        Platform.isWindows ? ProcessSignal.sigterm : ProcessSignal.sigkill,
      );
      return -1;
    },
  );

  if (timedOut) {
    final out = await stdoutFuture.timeout(
      const Duration(milliseconds: 100),
      onTimeout: () => '',
    );
    final err = await stderrFuture.timeout(
      const Duration(milliseconds: 100),
      onTimeout: () => '',
    );
    final timeoutMsg =
        'Process "$executable" timed out after ${timeout.inMilliseconds}ms';
    return ProcessResult(
      process.pid,
      -1,
      out,
      err.isEmpty ? timeoutMsg : '$err\n$timeoutMsg',
    );
  }

  final out = await stdoutFuture;
  final err = await stderrFuture;
  return ProcessResult(process.pid, exitCode, out, err);
}
