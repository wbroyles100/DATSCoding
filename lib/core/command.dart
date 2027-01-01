import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'windows_job.dart';

/// Starts one shell command in [folder]. Uses Windows PowerShell on Windows and
/// sh elsewhere. [input] says that text may be sent to it later.
Future<Process> startShell(String command, String folder,
    {bool input = false}) async {
  if (!Platform.isWindows) {
    // setsid gives the command its own group, so Stop ends its children too.
    return Process.start('setsid', ['sh', '-c', command],
        workingDirectory: folder);
  }
  final script = "\$ProgressPreference='SilentlyContinue'\n"
      '[Console]::OutputEncoding=[Text.Encoding]::UTF8\n'
      '$command\n'
      '\$ok = \$?\n'
      'if (\$null -ne \$LASTEXITCODE) { exit \$LASTEXITCODE }\n'
      'if (-not \$ok) { exit 1 }';
  // Plain text, not -EncodedCommand: that turns error messages into XML.
  // Process.start escapes the quotes in it.
  return Process.start(
    'powershell.exe',
    [
      '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass',
      // Otherwise PowerShell takes the input before the program gets it.
      if (input) ...['-InputFormat', 'None'],
      '-OutputFormat', 'Text', '-Command', script,
    ],
    workingDirectory: folder,
  );
}

/// Ends a command and everything it started.
Future<void> endShell(Process proc, WindowsJob? job) async {
  if (!Platform.isWindows) {
    await Process.run('kill', ['-KILL', '--', '-${proc.pid}']);
  } else if (job == null || !job.terminate()) {
    await Process.run('taskkill', ['/PID', '${proc.pid}', '/T', '/F']);
  }
}

/// Builds, tests, and downloads may take long; for anything else that is a sign
/// that it hangs.
final _build = RegExp(
    r'\b(flutter(\.bat)?\s+(build|test|pub|create|precache)|'
    r'dart(\.bat)?\s+(test|pub|run|compile)|'
    r'dotnet(\.exe)?\s+(build|test|publish|restore|pack|ef|tool|workload)|'
    r'gradlew?(\.bat)?|msbuild|cmake|ninja|cargo|mvn|docker\s+build|'
    r'(npm|pnpm|yarn)\s+(i|install|ci|run\s+build|build|test))\b',
    caseSensitive: false);

Duration timeLimit(String command, int buildMinutes) => Duration(
    minutes: _build.hasMatch(command) && buildMinutes > 5 ? buildMinutes : 5);

/// Runs one shell command in [folder] and returns its output for the model.
Future<String> runCommand(
  String command,
  String folder, {
  Duration timeout = const Duration(minutes: 5),
  required Future<void> cancel,
  void Function(String text)? onOutput,
}) async {
  final Process proc;
  try {
    proc = await startShell(command, folder);
  } on ProcessException catch (e) {
    return 'The command could not start: ${e.message}';
  }
  final job = Platform.isWindows ? WindowsJob.around(proc.pid) : null;
  unawaited(proc.stdin.close().catchError((_) {}));

  final out = _Tail();
  const decoder = Utf8Decoder(allowMalformed: true);
  void add(String s) {
    out.add(s);
    onOutput?.call(s);
  }

  final reading = Future.wait([
    proc.stdout.transform(decoder).forEach(add),
    proc.stderr.transform(decoder).forEach(add),
  ]);

  String? stopped;
  Future<void> kill(String why) async {
    if (stopped != null) return;
    stopped = why;
    await endShell(proc, job);
  }

  var ended = false;
  final timer = Timer(timeout,
      () => kill('Stopped by the app: it ran longer than the time limit of '
          '${timeout.inMinutes} minutes, so it did not finish. For a program '
          'that keeps running, such as a server, use start_command.'));
  unawaited(cancel.then((_) async {
    if (!ended) await kill('Stopped by the user.');
  }));
  final code = await proc.exitCode;
  ended = true;
  timer.cancel();
  job?.release();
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
