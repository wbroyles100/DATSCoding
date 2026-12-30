import 'dart:async';
import 'dart:io';

import 'package:dats_coding/core/background.dart';
import 'package:dats_coding/core/command.dart';
import 'package:dats_coding/core/workspace.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// Shared with other tests: real programs, started as the app does.
final dartExe = p.join(Platform.environment['FLUTTER_ROOT']!, 'bin', 'cache',
    'dart-sdk', 'bin', Platform.isWindows ? 'dart.exe' : 'dart');

/// A server that starts another program, writes both process numbers to a
/// file, and says what it is sent.
const _server = r'''
import 'dart:convert';
import 'dart:io';
Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    final child = await Process.start(Platform.resolvedExecutable,
        [Platform.script.toFilePath(), 'child'], mode: ProcessStartMode.detachedWithStdio);
    File('pids').writeAsStringSync('$pid ${child.pid}', flush: true);
    print('\x1b[32mListening\x1b[0m');
    await for (final s in stdin.transform(utf8.decoder)) {
      print('got ${jsonEncode(s)}');
      if (s.startsWith('q')) exit(7);
    }
  }
  await Future<void>.delayed(const Duration(minutes: 3));
}
''';

void main() {
  final never = Completer<void>().future;
  late Directory tmp;
  late BackgroundCommands commands;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('dats');
    File(p.join(tmp.path, 'server.dart')).writeAsStringSync(_server);
    commands = BackgroundCommands();
  });
  tearDown(() async {
    commands.close();
    for (var i = 0;; i++) {
      try {
        return tmp.deleteSync(recursive: true);
      } on FileSystemException {
        if (i == 50) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  });

  final serve = '& "$dartExe" server.dart';
  const wait = Duration(seconds: 30);
  List<int> pids() => [
        for (final n
            in File(p.join(tmp.path, 'pids')).readAsStringSync().split(' '))
          int.parse(n),
      ];
  Future<bool> alive(int pid) async => Platform.isWindows
      ? '${(await Process.run('tasklist', ['/FI', 'PID eq $pid', '/NH'])).stdout}'
          .contains(' $pid ')
      : Directory('/proc/$pid').existsSync();
  Future<void> gone(List<int> all) async {
    for (var i = 0;; i++) {
      var any = false;
      for (final n in all) {
        any = await alive(n) || any;
      }
      if (!any) return;
      if (i == 40) fail('Still running: $all');
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  test('runs on, takes input, and says how it ended', () async {
    final c = await commands.start(serve, tmp.path);
    expect(commands.running, [c]);
    final first = await c.read(wait, never);
    expect(first, 'Command 1 is running.\nListening');
    expect(await c.read(Duration.zero, never), contains('(no new output)'));
    await c.send('r');
    expect(await c.read(wait, never), contains('got "r"'));
    await c.send('q\n');
    await c.ended;
    final last = await c.read(wait, never);
    expect(last, startsWith('Command 1 has ended. Exit code: 7'));
    expect(last, contains(r'got "q\n"'));
    expect(commands.running, isEmpty);
    await gone(pids());
    expect(() => c.send('x'), throwsA(isA<ToolError>()));
  });

  test('stop and close leave nothing behind', () async {
    final a = await commands.start(serve, tmp.path);
    await a.read(wait, never);
    final first = pids();
    expect(await alive(first[1]), isTrue);
    await a.stop();
    await gone(first);
    expect(await a.read(Duration.zero, never), contains('was stopped'));

    final b = await commands.start(serve, tmp.path);
    await b.read(wait, never);
    expect(pids(), isNot(first));
    commands.close();
    await gone(pids());
    await expectLater(commands.start('echo x', tmp.path), throwsA(isA<ToolError>()));
  });

  test('a forced end of the app ends them too', () async {
    // Stands in for the app: starts the command, then hangs until it is killed.
    final app = File(p.join(tmp.path, 'app.dart'))..writeAsStringSync('''
import 'package:dats_coding/core/command.dart';
import 'package:dats_coding/core/windows_job.dart';
Future<void> main(List<String> args) async {
  final proc = await startShell(args[0], args[1], input: true);
  if (WindowsJob.around(proc.pid) == null) throw 'no job';
  proc.stdout.drain<void>();
  await Future<void>.delayed(const Duration(minutes: 3));
}''');
    final proc = await Process.start(dartExe, [
      '--packages=${p.absolute('.dart_tool', 'package_config.json')}',
      app.path, serve, tmp.path, //
    ]);
    final errors = proc.stderr.transform(systemEncoding.decoder).join();
    final file = File(p.join(tmp.path, 'pids'));
    for (var i = 0; !file.existsSync() || file.lengthSync() == 0; i++) {
      if (i == 200) {
        proc.kill();
        fail(await errors);
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(await alive(pids()[1]), isTrue);
    proc.kill(ProcessSignal.sigkill);
    await gone(pids());
  }, skip: !Platform.isWindows);

  test('only a few at once, and unknown ones are explained', () async {
    expect(() => commands.find(1), throwsA(isA<ToolError>()));
    for (var i = 0; i < BackgroundCommands.maxRunning; i++) {
      await commands.start(Platform.isWindows ? 'Start-Sleep 60' : 'sleep 60', tmp.path);
    }
    await expectLater(commands.start('echo x', tmp.path), throwsA(isA<ToolError>()));
    await commands.find(2).stop();
    expect(await (await commands.start('echo x', tmp.path)).read(wait, never), contains('x'));
    expect(() => commands.find(9), throwsA(predicate((e) => '$e'.contains('Start-Sleep') || '$e'.contains('sleep'))));
  });

  test('much output is cut at the front', () async {
    final c = await commands.start(
        Platform.isWindows ? r'1..40000 | % { "line $_" }' : 'seq -f "line %g" 40000', tmp.path);
    await c.ended;
    final out = await c.read(Duration.zero, never);
    expect(out, contains('earlier output left out'));
    expect(out, endsWith('line 40000'));
    expect(out.length, lessThan(13000));
  }, timeout: const Timeout(Duration(minutes: 1)));

  test('control codes and overwritten lines are left out', () {
    expect(withoutCodes('\x1b[1;32mok\x1b[0m\r\n\x1b]0;title\x07next\x07'), 'ok\nnext');
    expect(withoutCodes('10%\r50%\r100%\ndone\r'), '100%\ndone');
    expect(withoutCodes('a\tb\x00c'), 'a\tbc');
  });

  test('which keys go to flutter run without a question', () async {
    Future<BackgroundCommand> c(String command) => commands.start(command, tmp.path);
    // These fail to start or end at once; only their text counts here.
    final run = await c('flutter run --not-an-option');
    expect(['r', 'R', 'q', 'h', 'c'].every(run.isFlutterKey), isTrue);
    expect(['d', 'rm', 'r\nx', '', 'w'].any(run.isFlutterKey), isFalse);
    await run.stop();
    for (final other in ['echo flutter run', 'flutter runx', 'flutter run; echo x', r'flutter run $x']) {
      final o = await c(other);
      expect(o.isFlutterKey('q'), isFalse, reason: other);
      await o.stop();
    }
  });

  test('builds may take longer than other commands', () {
    for (final b in ['flutter build apk', 'cd api; dotnet build', r'.\gradlew assembleDebug', 'npm ci']) {
      expect(timeLimit(b, 30).inMinutes, 30, reason: b);
    }
    for (final o in ['dotnet run', 'echo build', 'flutter run', 'git status']) {
      expect(timeLimit(o, 30).inMinutes, 5, reason: o);
    }
  });
}
