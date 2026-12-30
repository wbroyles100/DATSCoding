import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'windows_job.dart';

/// Runs one shell command in [folder] and returns its output for the model.
/// Uses Windows PowerShell on Windows and sh elsewhere.
Future<String> runCommand(
  String command,
  String folder, {
  Duration timeout = const Duration(minutes: 5),
  required Future<void> cancel,
}) async {
  final Process proc;
  try {
    if (Platform.isWindows) {
      final script = "\$ProgressPreference='SilentlyContinue'\n"
          '[Console]::OutputEncoding=[Text.Encoding]::UTF8\n'
          '$command\n'
          '\$ok = \$?\n'
          'if (\$null -ne \$LASTEXITCODE) { exit \$LASTEXITCODE }\n'
          'if (-not \$ok) { exit 1 }';
      // Plain text, not -EncodedCommand: that turns error messages into XML.
      // Process.start escapes the quotes in it.
      proc = await Process.start(
        'powershell.exe',
        [
          '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass',
          '-OutputFormat', 'Text', '-Command', script,
        ],
        workingDirectory: folder,
      );
    } else {
      // setsid gives the command its own group, so Stop ends its children too.
      proc = await Process.start('setsid', ['sh', '-c', command],
          workingDirectory: folder);
    }
  } on ProcessException catch (e) {
    return 'The command could not start: ${e.message}';
  }
  final job = Platform.isWindows ? WindowsJob.around(proc.pid) : null;
  unawaited(proc.stdin.close().catchError((_) {}));

  final out = _Tail();
  const decoder = Utf8Decoder(allowMalformed: true);
  final reading = Future.wait([
    proc.stdout.transform(decoder).forEach(out.add),
    proc.stderr.transform(decoder).forEach(out.add),
  ]);

  String? stopped;
  Future<void> kill(String why) async {
    if (stopped != null) return;
    stopped = why;
    if (Platform.isWindows) {
      if (job == null || !job.terminate()) {
        await Process.run('taskkill', ['/PID', '${proc.pid}', '/T', '/F']);
      }
    } else {
      await Process.run('kill', ['-KILL', '--', '-${proc.pid}']);
    }
  }

  var ended = false;
  final timer = Timer(timeout,
      () => kill('Stopped: it ran longer than ${timeout.inMinutes} minutes.'));
  unawaited(cancel.then((_) async {
    if (!ended) await kill('Stopped by the user.');
  }));
  final code = await proc.exitCode;
  ended = true;
  timer.cancel();
  job?.close();
  // A background child can hold the pipes open, so do not wait for ever.
  await reading.timeout(const Duration(seconds: 2), onTimeout: () => []);
  final text = out.text.trim();
  return [
    stopped ?? 'Exit code: $code',
    text.isEmpty ? '(no output)' : text,
  ].join('\n');
}

/// Keeps the beginning and the end of long output.
class _Tail {
  static const _half = 8000;
  String _head = '';
  String _tail = '';
  bool _cut = false;

  void add(String s) {
    final room = _half - _head.length;
    if (room > 0) {
      final n = s.length < room ? s.length : room;
      _head += s.substring(0, n);
      s = s.substring(n);
    }
    _tail += s;
    if (_tail.length > _half) {
      _tail = _tail.substring(_tail.length - _half);
      _cut = true;
    }
  }

  String get text => _cut ? '$_head\n[... output cut ...]\n$_tail' : '$_head$_tail';
}
