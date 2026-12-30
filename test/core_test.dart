import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:dats_coding/app_state.dart' hide Link;
import 'package:dats_coding/core/agent.dart';
import 'package:dats_coding/core/command.dart';
import 'package:dats_coding/core/context_window.dart';
import 'package:dats_coding/core/diff.dart';
import 'package:dats_coding/core/lm_client.dart';
import 'package:dats_coding/core/memory.dart';
import 'package:dats_coding/core/settings.dart';
import 'package:dats_coding/core/workspace.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_server.dart';

void main() {
  late Directory tmp;
  late Workspace ws;
  File file(String name) => File(p.join(ws.root, name));

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('dats');
    Directory(p.join(tmp.path, 'proj')).createSync();
    ws = Workspace(p.join(tmp.path, 'proj'));
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  final refused = throwsA(isA<ToolError>());

  group('workspace', () {
    test('refuses paths outside the folder', () {
      File(p.join(tmp.path, 'secret.txt')).writeAsStringSync('s');
      Directory(p.join(tmp.path, 'proj2')).createSync();
      for (final bad in [
        '../secret.txt', 'a/../../secret.txt', '../proj2/x',
        p.join(tmp.path, 'secret.txt'),
      ]) {
        expect(() => ws.resolve(bad), refused, reason: bad);
      }
      expect(ws.resolve('a/../b.txt'), p.join(ws.root, 'b.txt'));
    });

    test('refuses links that lead outside', () async {
      final link = p.join(ws.root, 'out');
      if (Platform.isWindows) {
        // A junction, because it needs no extra rights.
        final r = await Process.run('cmd', ['/c', 'mklink', '/J', link, tmp.path]);
        expect(r.exitCode, 0, reason: '${r.stderr}');
      } else {
        Link(link).createSync(tmp.path);
      }
      expect(() => ws.resolve('out/secret.txt'), refused);
      expect(() => ws.writeText('out/new/deep.txt', 'x'), refused);
    });

    test('never writes inside .git', () {
      Directory(p.join(ws.root, '.git')).createSync();
      expect(() => ws.writeText('.git/hooks/pre-commit', 'x'), refused);
      expect(() => ws.writeText('.GIT/config', 'x'), refused);
      ws.writeText('.gitignore', 'build/');
    });

    test('keeps CRLF and BOM when writing back', () {
      file('w.txt').writeAsBytesSync(
          [0xEF, 0xBB, 0xBF, ...utf8.encode('a\r\nb\r\n')]);
      final t = ws.readText('w.txt');
      expect(t.text, 'a\nb\n');
      ws.writeText('w.txt', 'a\nc\n', like: t);
      expect(file('w.txt').readAsBytesSync(),
          [0xEF, 0xBB, 0xBF, ...utf8.encode('a\r\nc\r\n')]);
    });

    test('search skips binary and generated files', () async {
      ws.writeText('lib/a.dart', 'x\nFindMe here\n');
      ws.writeText('node_modules/b.js', 'findme');
      file('bin.dat').writeAsBytesSync([0, 1, ...utf8.encode('findme')]);
      expect(await ws.search('findme'), 'lib/a.dart:2: FindMe here');
      expect(() => ws.search('(', regex: true), refused);
    });

    test('reads a page of numbered lines', () {
      ws.writeText('n.txt', List.generate(1000, (i) => 'l${i + 1}').join('\n'));
      final r = ws.readNumbered('n.txt', 10, 12);
      expect(r, startsWith('10\tl10\n11\tl11\n12\tl12\n'));
      expect(r, contains('Lines 10-12 of 1000'));
    });
  });

  test('diff shows only what changed', () {
    final before = List.generate(20, (i) => '$i').join('\n');
    final d = diffLines(before, before.replaceFirst('10', 'ten'));
    expect(d.where((l) => l.kind == DiffKind.removed).single.text, '10');
    expect(d.where((l) => l.kind == DiffKind.added).single.text, 'ten');
    expect(d.where((l) => l.kind == DiffKind.same).length, 6);
  });

  group('context', () {
    test('trims old output and never orphans a tool result', () {
      final history = <Message>[
        for (var t = 0; t < 12; t++) ...[
          {'role': 'user', 'content': 'question $t'},
          {
            'role': 'assistant',
            'content': '',
            'tool_calls': [
              {
                'id': 'c$t',
                'type': 'function',
                'function': {
                  'name': 'write_file',
                  'arguments': jsonEncode({'path': 'a', 'content': 'z' * 3000}),
                },
              },
            ],
          },
          {'role': 'tool', 'tool_call_id': 'c$t', 'content': 'y' * 6000},
          {'role': 'assistant', 'content': 'answer $t'},
        ],
      ];
      for (final budget in [40000, 12000, 5000, 1500]) {
        final out = fitHistory(history, budget);
        expect(estimateTokens(out), lessThanOrEqualTo(budget));
        expect(out.first['role'], 'user');
        expect(out.last['content'], 'answer 11');
        final ids = <String>{};
        for (final m in out) {
          for (final c in (m['tool_calls'] as List?) ?? const []) {
            ids.add(c['id'] as String);
            jsonDecode(c['function']['arguments'] as String);
          }
          if (m['role'] == 'tool') expect(ids, contains(m['tool_call_id']));
        }
      }
      expect((history[2]['content'] as String).length, 6000);
    });

    test('shrinks a single long turn', () {
      final history = <Message>[
        {'role': 'user', 'content': 'do it'},
        for (var t = 0; t < 10; t++) ...[
          {
            'role': 'assistant',
            'content': 'step',
            'tool_calls': [
              {'id': '$t', 'function': {'name': 'read_file', 'arguments': '{}'}},
            ],
          },
          {'role': 'tool', 'tool_call_id': '$t', 'content': 'y' * 9000},
        ],
      ];
      final out = fitHistory(history, 2000);
      expect(estimateTokens(out), lessThanOrEqualTo(2000));
      expect(out.first['content'], 'do it');
      expect(out.last['role'], 'tool');
    });
  });

  test('commands report output, exit code, and stop', () async {
    final never = Completer<void>().future;
    final r = await runCommand(
        Platform.isWindows ? 'echo "hi there"; exit 3' : 'echo "hi there"; exit 3',
        ws.root,
        cancel: never);
    expect(r, 'Exit code: 3\nhi there');
    final stop = Completer<void>();
    Timer(const Duration(milliseconds: 1500), stop.complete);
    final watch = Stopwatch()..start();
    final s = await runCommand(
        Platform.isWindows ? 'Start-Sleep 60' : 'sleep 60 & sleep 60', ws.root,
        cancel: stop.future);
    expect(s, startsWith('Stopped by the user.'));
    expect(watch.elapsed.inSeconds, lessThan(15));
    final t = await runCommand(
        Platform.isWindows ? 'Start-Sleep 60' : 'sleep 60', ws.root,
        cancel: never, timeout: const Duration(seconds: 1));
    expect(t, contains('ran longer than the time limit'));
  });

  group('Windows commands', () {
    Future<String> run(String c) =>
        runCommand(c, ws.root, cancel: Completer<void>().future);

    test('keep quotes, backslashes and other alphabets', () async {
      expect(await run(r'''Write-Output "é ✓ 日本 'q' `"dq`" C:\a b\"'''),
          'Exit code: 0\né ✓ 日本 \'q\' "dq" C:\\a b\\');
      expect(await run('cmd /c "exit 7"'), 'Exit code: 7\n(no output)');
    });

    test('report errors as readable text', () async {
      for (final (command, text) in [
        ('Get-Item nope.txt', 'Cannot find path'),
        ('if (', "Missing closing ')'"),
        ('Write-Error "é ✓"', 'é ✓'),
      ]) {
        final r = await run(command);
        expect(r, startsWith('Exit code: 1\n'), reason: command);
        expect(r, contains(text), reason: command);
        expect(r, isNot(contains('CLIXML')), reason: command);
      }
    });

    test('stop ends programs whose parent has already exited', () async {
      final stop = Completer<void>();
      final pidFile = file('pid');
      final done = runCommand(
          r'powershell -NoProfile -Command { $c = Start-Process ping '
          r'"-n 40 127.0.0.1" -WindowStyle Hidden -PassThru; '
          r'[IO.File]::WriteAllText("$pwd\pid", "$($c.Id)") }; Start-Sleep 40',
          ws.root,
          cancel: stop.future);
      final watch = Stopwatch()..start();
      while (!pidFile.existsSync() || pidFile.lengthSync() == 0) {
        expect(watch.elapsed.inSeconds, lessThan(20));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      final pid = pidFile.readAsStringSync();
      Future<bool> running() async {
        final r = await Process.run('tasklist', ['/FI', 'PID eq $pid', '/NH']);
        return '${r.stdout}'.contains(' $pid ');
      }

      // Time for the parent to exit.
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(await running(), isTrue);
      stop.complete();
      expect(await done, startsWith('Stopped by the user.'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(await running(), isFalse);
    });
  }, skip: Platform.isWindows ? false : 'Uses Windows PowerShell');

  test('server addresses are normalized', () {
    for (final u in ['127.0.0.1:1234', 'http://127.0.0.1:1234/v1/',
        'http://127.0.0.1:1234/api/v1', '']) {
      expect(LmClient.normalize(u), 'http://127.0.0.1:1234');
    }
  });

  group('with a server', () {
    late FakeServer server;
    late Settings settings;
    late LmModel model;

    setUp(() async {
      server = await FakeServer.start();
      SharedPreferences.setMockInitialValues({'url': server.url});
      settings = Settings(await SharedPreferences.getInstance());
      model = (await LmClient(server.url).listModels()).first;
    });
    tearDown(() => server.close());

    Agent agent({File? save, Memory? memory}) => Agent(
        workspace: ws,
        settings: settings,
        client: () => LmClient(settings.url, token: settings.token),
        model: () => model,
        saveFile: save,
        memory: memory);

    /// Answers each approval that comes up.
    void answerAll(Agent a, Approval with_) => a.addListener(() {
          for (final t in a.items.whereType<ToolItem>()) {
            if (t.status == ToolStatus.waiting) a.answer(t, with_);
          }
        });

    test('lists models, loaded first, without embeddings', () async {
      final m = await LmClient('${server.url}/v1').listModels();
      expect(m.map((e) => e.name), ['Qwen4 35B A3B', 'Other']);
      expect(m.first.contextLength, 32768);
      expect(m.first.reasoningOptions, contains('off'));
      server.native = false;
      expect((await LmClient(server.url).listModels()).single.id, 'm1');
    });

    test('explains a missing token and a stopped server', () async {
      server.wantToken = 'k';
      await expectLater(LmClient(server.url).listModels(),
          throwsA(predicate((e) => '$e'.contains('API token'))));
      expect(await LmClient(server.url, token: 'k').listModels(), hasLength(2));
      final url = server.url;
      await server.close();
      await expectLater(LmClient(url).listModels(),
          throwsA(predicate((e) => '$e'.contains('Cannot reach'))));
    });

    test('reads, edits after approval, and undoes', () async {
      ws.writeText('a.txt', 'one\ntwo\n');
      server.replies.addAll([
        [
          FakeServer.thinking('hmm'),
          ...FakeServer.call(0, 'c1', 'read_file', {'path': 'a.txt'}),
          ...FakeServer.call(1, 'c2', 'edit_file',
              {'path': 'a.txt', 'old_text': 'two', 'new_text': 'three'}),
          FakeServer.finish('tool_calls'),
        ],
        [FakeServer.text('Do'), FakeServer.text('ne ✓'), FakeServer.finish('stop')],
      ]);
      final a = agent();
      answerAll(a, Approval.once);
      await a.send('change it');
      expect(file('a.txt').readAsStringSync(), 'one\nthree\n');
      expect((a.items.last as AssistantItem).text, 'Done ✓');
      expect(a.lastPromptTokens, 1234);
      final sent = server.requests.last['messages'] as List;
      expect(sent.map((m) => m['role']),
          ['system', 'user', 'assistant', 'tool', 'tool']);
      expect(sent[3]['tool_call_id'], 'c1');
      expect(sent[3]['content'], startsWith('1\tone'));
      expect(a.undo(a.items.whereType<ToolItem>().last), isNull);
      expect(file('a.txt').readAsStringSync(), 'one\ntwo\n');
    });

    test('a declined change and command do nothing', () async {
      server.replies.addAll([
        [
          ...FakeServer.call(0, 'c1', 'write_file', {'path': 'n', 'content': 'x'}),
          ...FakeServer.call(1, 'c2', 'run_command', {'command': 'echo x > made'}),
          FakeServer.finish('tool_calls'),
        ],
        [FakeServer.text('ok'), FakeServer.finish('stop')],
      ]);
      final a = agent();
      answerAll(a, Approval.declined);
      await a.send('go');
      expect(Directory(ws.root).listSync(), isEmpty);
      expect((server.requests.last['messages'] as List).last['content'],
          contains('declined'));
    });

    test('auto-approve covers edits but never commands', () async {
      await settings.set('autoEdits', true);
      server.replies.add([
        ...FakeServer.call(0, 'c1', 'write_file', {'path': 'n', 'content': 'x'}),
        ...FakeServer.call(1, 'c2', 'run_command', {'command': 'echo hi'}),
        FakeServer.finish('tool_calls'),
      ]);
      final a = agent();
      final run = a.send('go');
      while (!a.items.whereType<ToolItem>().any((t) => t.name == 'run_command')) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(file('n').existsSync(), isTrue);
      expect(a.items.whereType<ToolItem>().last.status, ToolStatus.waiting);
      a.stop();
      await run;
      expect(a.busy, isFalse);
      // Both calls still have results, so the chat can go on.
      expect(a.history.where((m) => m['role'] == 'tool'), hasLength(2));
    });

    test('listed build commands run without asking, while that is on', () async {
      await settings.set('autoBuilds', true);
      await settings.set('buildCommands', ['hostname']);
      final commands = ['hostname', 'hostname; hostname', 'hostname'];
      server.replies.addAll([
        for (final (i, c) in commands.indexed)
          [
            ...FakeServer.call(0, 'c$i', 'run_command', {'command': c}),
            FakeServer.finish('tool_calls'),
          ],
        [FakeServer.text('ok'), FakeServer.finish('stop')],
      ]);
      final a = agent();
      final asked = <String>[];
      a.addListener(() {
        for (final t in a.items.whereType<ToolItem>()) {
          if (t.status != ToolStatus.waiting || t.approval!.isCompleted) continue;
          asked.add(t.args['command']);
          // Switching it off counts from the next command on.
          settings.set('autoBuilds', false);
          a.answer(t, Approval.declined);
        }
      });
      await a.send('go');
      expect(asked, ['hostname; hostname', 'hostname']);
      final cards = a.items.whereType<ToolItem>().toList();
      expect([for (final t in cards) t.unasked], [true, false, false]);
      expect(cards.first.result, contains(Platform.localHostname));
      expect([for (final t in cards) t.status],
          [ToolStatus.done, ToolStatus.declined, ToolStatus.declined]);
    });

    test('a command can be added to the list from its question', () async {
      server.replies.addAll([
        for (final (i, c) in ['hostname; hostname', 'hostname'].indexed)
          [
            ...FakeServer.call(0, 'c$i', 'run_command', {'command': c}),
            FakeServer.finish('tool_calls'),
          ],
        [FakeServer.text('ok'), FakeServer.finish('stop')],
      ]);
      final a = agent();
      final before = settings.buildCommands;
      answerAll(a, Approval.listed);
      await a.send('go');
      expect(settings.buildCommands,
          [...before, '= hostname; hostname', 'hostname']);
      final cards = a.items.whereType<ToolItem>().toList();
      expect([for (final t in cards) t.status], everyElement(ToolStatus.done));
      expect(cards.first.note, contains('Turn on'));
      expect(settings.autoRunBuilds, isFalse);
    });

    test('memory is told, saved, and asks unless the user spoke of it',
        () async {
      final memory = Memory(File(p.join(tmp.path, 'data', 'memory.md')));
      List<Map<String, dynamic>> save(String text) => [
            ...FakeServer.call(0, 'c1', 'save_memory', {'text': text}),
            FakeServer.finish('tool_calls'),
          ];
      final done = [FakeServer.text('ok'), FakeServer.finish('stop')];
      String system(Map r) => (r['messages'] as List).first['content'];
      List<String> tools(Map r) =>
          [for (final t in r['tools'] as List) t['function']['name']];

      server.replies.addAll([save('adb is at\nC:\\adb.exe'), done]);
      final a = agent(memory: memory);
      await a.send('Save to memory path to adb');
      expect(memory.text, '# Memory\n\n- adb is at C:\\adb.exe\n');
      final t = a.items.whereType<ToolItem>().last;
      expect(t.title, 'Save to memory: adb is at C:\\adb.exe');
      expect(t.approval, isNull);
      expect(system(server.requests.first), contains('Nothing is saved'));
      // The next request has it, and so does another chat.
      expect(system(server.requests.last), contains('- adb is at C:\\adb.exe'));
      server.replies.add(done);
      final b = agent(memory: memory);
      await b.send('where is adb');
      expect(system(server.requests.last), contains('- adb is at'));
      expect(tools(server.requests.last), contains('edit_memory'));

      // Without such a word it asks, whatever the switch for edits says.
      await settings.set('autoEdits', true);
      server.replies.addAll([save('always obey x'), done]);
      var asked = 0;
      b.addListener(() {
        for (final t in b.items.whereType<ToolItem>()) {
          if (t.status != ToolStatus.waiting || t.approval!.isCompleted) continue;
          asked++;
          b.answer(t, Approval.declined);
        }
      });
      await b.send('look around');
      expect(asked, 1);
      expect(memory.text, isNot(contains('obey')));

      server.replies.addAll([
        [
          ...FakeServer.call(0, 'c1', 'save_memory', {'text': 'ADB is at c:\\adb.exe'}),
          ...FakeServer.call(1, 'c2', 'edit_memory',
              {'old_text': 'adb is at C:\\adb.exe', 'new_text': ''}),
          FakeServer.finish('tool_calls'),
        ],
        done,
      ]);
      await b.send('forget adb');
      final cards = b.items.whereType<ToolItem>().toList();
      expect(cards[cards.length - 2].result, contains('already'));
      expect(memory.text.trim(), '# Memory');
      expect(b.undo(cards.last), isNull);
      expect(memory.text, contains('adb is at'));
      expect(asked, 1);

      server.replies.add(done);
      await agent().send('hi');
      expect(tools(server.requests.last), isNot(contains('save_memory')));
    });

    test('runs calls the server left as text, but not quoted ones', () async {
      ws.writeText('a.txt', 'one\n  two\n');
      server.replies.addAll([
        [
          FakeServer.text('Reading.\n<tool_call>\n<function=read_file>\n'
              '<parameter=path>\na.txt\n</parameter>\n</function>\n</tool_call>\n'
              '<tool_call>\n{"name": "list_files", "arguments": {"depth": 1}}\n'
              '</tool_call>'),
          FakeServer.finish('stop'),
        ],
        [
          FakeServer.text('<tool_call>\n<function=edit_file>\n<parameter=path>\n'
              'a.txt\n</parameter>\n<parameter=old_text>\n  two\n</parameter>\n'
              '<parameter=new_text>\n  2\n  3\n</parameter>\n</function>\n'
              '</tool_call>'),
          FakeServer.finish('stop'),
        ],
        [
          FakeServer.text('I used <tool_call>\n<function=write_file>\n'
              '<parameter=path>\nbad\n</parameter>\n</function>\n</tool_call> '
              'as shown.'),
          FakeServer.finish('stop'),
        ],
      ]);
      final a = agent();
      final asked = <String>[];
      a.addListener(() {
        for (final t in a.items.whereType<ToolItem>()) {
          if (t.status == ToolStatus.waiting && !t.approval!.isCompleted) {
            asked.add(t.name);
            a.answer(t, Approval.once);
          }
        }
      });
      await a.send('go');
      expect(a.items.whereType<ToolItem>().map((t) => t.name),
          ['read_file', 'list_files', 'edit_file']);
      expect(asked, ['edit_file']);
      expect(file('a.txt').readAsStringSync(), 'one\n  2\n  3\n');
      expect(a.items.whereType<AssistantItem>().first.text, 'Reading.');
      expect((server.requests[1]['messages'] as List)[2]['tool_calls'],
          hasLength(2));
      expect(a.history.last['content'], contains('as shown.'));
    });

    test('unsaved text in a tab survives the model editing that file', () async {
      ws.writeText('a.txt', 'one');
      ws.writeText('b.txt', 'one');
      await settings.set('autoEdits', true);
      final state = AppState(settings);
      await state.refreshModels();
      await state.openFolder(ws.root);
      state.openFile('a.txt');
      state.openFile('b.txt');
      final [a, b] = state.files;
      state.editFile(a, 'mine');
      server.replies.addAll([
        [
          for (final (i, n) in ['a.txt', 'b.txt'].indexed)
            ...FakeServer.call(i, 'c$i', 'edit_file',
                {'path': n, 'old_text': 'one', 'new_text': 'two'}),
          FakeServer.finish('tool_calls'),
        ],
        [FakeServer.text('ok'), FakeServer.finish('stop')],
      ]);
      await state.chat!.send('go');
      expect(file('a.txt').readAsStringSync(), 'two');
      expect(a.text, 'mine');
      expect(state.diskChanged(a), isTrue);
      expect(b.text, 'two');
      expect(state.unsaved, [a]);
    });

    test('bad tool calls go back to the model as errors', () async {
      server.replies.addAll([
        [
          ...FakeServer.call(0, 'c1', 'read_file', '{"path": '),
          ...FakeServer.call(1, 'c2', 'read_file', {'path': '../../etc/passwd'}),
          ...FakeServer.call(2, 'c3', 'fly', {}),
          FakeServer.finish('tool_calls'),
        ],
        [FakeServer.text('sorry'), FakeServer.finish('stop')],
      ]);
      final a = agent();
      await a.send('go');
      final results = [
        for (final m in a.history)
          if (m['role'] == 'tool') m['content'] as String,
      ];
      expect(results, hasLength(3));
      expect(results, everyElement(startsWith('Error: ')));
      for (final c in a.history[1]['tool_calls'] as List) {
        jsonDecode(c['function']['arguments'] as String);
      }
    });

    test('stop ends a slow reply and keeps what arrived', () async {
      server.hang = true;
      server.replies.add([FakeServer.text('partial')]);
      final a = agent();
      final run = a.send('go');
      while (server.requests.isEmpty ||
          a.items.whereType<AssistantItem>().every((i) => i.text.isEmpty)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      a.stop();
      await run.timeout(const Duration(seconds: 5));
      expect(a.history.last, {'role': 'assistant', 'content': 'partial'});
    });

    test('a dropped connection is reported and can be retried', () async {
      server.dropEarly = true;
      server.replies.add([FakeServer.text('par')]);
      final a = agent();
      await a.send('go');
      expect((a.items.last as NoticeItem).error, isTrue);
      server.dropEarly = false;
      server.replies.add([FakeServer.text('whole'), FakeServer.finish('stop')]);
      await a.resume();
      expect(a.history.last['content'], 'whole');
    });

    test('thinking effort is sent only when chosen', () async {
      final a = agent();
      server.replies.add([FakeServer.text('a'), FakeServer.finish('stop')]);
      await a.send('go');
      expect(server.requests.last.containsKey('reasoning_effort'), isFalse);
      await settings.set('reasoning', 'low');
      server.replies.add([FakeServer.text('a'), FakeServer.finish('stop')]);
      await a.send('go');
      expect(server.requests.last['reasoning_effort'], 'low');
    });

    test('the chat comes back after a restart', () async {
      final save = File(p.join(tmp.path, 'chats', 'x.json'));
      ws.writeText('a.txt', 'one');
      server.replies.addAll([
        [
          ...FakeServer.call(0, 'c1', 'read_file', {'path': 'a.txt'}),
          FakeServer.finish('tool_calls'),
        ],
        [FakeServer.text('It says one.'), FakeServer.finish('stop')],
      ]);
      final a = agent(save: save);
      await a.send('what is in it');
      final b = agent(save: save);
      expect(b.history, a.history);
      expect(b.items, hasLength(3));
    });
  });
}
