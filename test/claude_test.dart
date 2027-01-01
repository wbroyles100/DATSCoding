import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:dats_coding/core/build_commands.dart';
import 'package:dats_coding/core/chat.dart';
import 'package:dats_coding/core/claude_chat.dart';
import 'package:dats_coding/core/claude_program.dart';
import 'package:dats_coding/core/images.dart';
import 'package:dats_coding/core/memory.dart';
import 'package:dats_coding/core/settings.dart';
import 'package:dats_coding/core/workspace.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Directory built;
  late ClaudeProgram fake;
  late Directory tmp;
  late Workspace ws;
  late Settings settings;
  final open = <ClaudeChat>[];
  File file(String name) => File(p.join(ws.root, name));

  setUpAll(() {
    built = Directory.systemTemp.createTempSync('fakeclaude');
    final dart = p.join(Platform.environment['FLUTTER_ROOT']!, 'bin', 'cache',
        'dart-sdk', 'bin', Platform.isWindows ? 'dart.exe' : 'dart');
    final out = p.join(built.path, 'fake.dill');
    final r = Process.runSync(
        dart, ['compile', 'kernel', 'test/fake_claude.dart', '-o', out]);
    expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
    fake = ClaudeProgram(dart, [out]);
  });
  tearDownAll(() => built.deleteSync(recursive: true));

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('dats');
    Directory(p.join(tmp.path, 'proj')).createSync();
    ws = Workspace(p.join(tmp.path, 'proj'));
    SharedPreferences.setMockInitialValues({});
    settings = Settings(await SharedPreferences.getInstance());
  });
  tearDown(() async {
    for (final c in open) {
      c.close();
    }
    open.clear();
    // Windows keeps the folder in use until the programs have ended.
    for (var i = 0; ; i++) {
      try {
        tmp.deleteSync(recursive: true);
        return;
      } on FileSystemException {
        if (i == 50) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  });

  void config(Map<String, String> c) =>
      file('fake.json').writeAsStringSync(jsonEncode(c));
  List<Map> log() => [
        if (file('fake.log').existsSync())
          for (final l in file('fake.log').readAsLinesSync())
            jsonDecode(l) as Map,
      ];
  List<Object?> prompts() => [
        for (final l in log())
          if (l['type'] == 'user') l['message']['content'],
      ];
  ClaudeChat chat(
      {File? save, ClaudeProgram? Function()? find, Memory? memory}) {
    final c = ClaudeChat(
        workspace: ws,
        settings: settings,
        saveFile: save,
        memory: memory,
        find: find ?? () => fake,
        stopWait: const Duration(milliseconds: 500));
    open.add(c);
    return c;
  }

  Future<void> until(bool Function() ok) async {
    for (var i = 0; !ok(); i++) {
      if (i > 1000) fail('Waited too long.');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  /// Sends a request that needs an answer, and gives that answer.
  Future<ToolItem> answer(ClaudeChat c, String kind, Map input, Approval a,
      {void Function(ToolItem item)? before}) async {
    final turn = c.send('$kind ${jsonEncode(input)}');
    await until(() => c.waiting);
    final item = c.items.whereType<ToolItem>().last;
    before?.call(item);
    c.answer(item, a);
    await turn;
    return item;
  }

  String lastText(ClaudeChat c) => c.items.whereType<AssistantItem>().last.text;
  NoticeItem notice(ClaudeChat c) => c.items.whereType<NoticeItem>().last;

  Future<ToolItem> use(ClaudeChat c, String tool, Map input) async {
    await c.send('use $tool ${jsonEncode(input)}');
    return c.items.whereType<ToolItem>().last;
  }

  group('modes', () {
    test('a new chat asks first, and each mode reaches Claude Code', () async {
      final save = file('../chat.json');
      final c = chat(save: save);
      expect(c.mode, ClaudeMode.ask);
      await c.setMode(ClaudeMode.auto);
      final item = await use(c, 'Bash', {'command': 'x'});
      expect(item.status, ToolStatus.done);
      expect(item.approval, isNull);
      List args() => log().lastWhere((l) => l['args'] != null)['args'];
      expect(args(), containsAllInOrder(['--permission-mode', 'auto']));

      // While it runs, and back again.
      await c.setMode(ClaudeMode.ask);
      expect(log().last['request']['mode'], 'default');
      await answer(c, 'run', {'command': 'y'}, Approval.declined);
      await c.setMode(ClaudeMode.plan);
      c.close();

      final again = chat(save: save);
      expect(again.mode, ClaudeMode.plan);
      await again.send('hello');
      expect(args(), containsAllInOrder(['--permission-mode', 'plan']));
      expect(args(), containsAllInOrder(['--resume', 's1']));
      expect(again.mode, ClaudeMode.plan);
      expect(chat().mode, ClaudeMode.ask);
      for (final l in log().where((l) => l['args'] != null)) {
        expect('${l['args']}', isNot(contains('ypass')));
        expect('${l['args']}', isNot(contains('dangerously')));
      }
    });

    test('says so when a mode is not offered', () async {
      config({'modes': 'no'});
      final c = chat();
      await c.send('hello');
      await c.setMode(ClaudeMode.auto);
      expect(c.mode, ClaudeMode.ask);
      expect(notice(c).text, contains('stays in "Ask first"'));
      expect(notice(c).text, contains('not available for your plan'));
      // Chosen before it runs, it is found out at the start.
      final d = chat();
      await d.setMode(ClaudeMode.auto);
      await d.send('hello');
      expect(d.mode, ClaudeMode.ask);
      expect(notice(d).text, contains('did not go into "Automatic"'));
    });

    test('our own rules hold in Automatic', () async {
      final memory = Memory(File(p.join(tmp.path, 'data', 'memory.md')));
      final c = chat(memory: memory);
      await c.setMode(ClaudeMode.auto);
      final inside = file('a.txt').path;
      await c.send('write ${jsonEncode({'file_path': inside, 'content': 'x'})}');
      expect(file('a.txt').readAsStringSync(), 'x');
      memory.file.parent.createSync();
      // The message names the memory, so our rule lets this one go ahead.
      await c.send('write ${jsonEncode({
            'file_path': memory.file.path, 'content': '# Memory\n- a\n', //
          })}');
      expect(c.items.whereType<ToolItem>().last.memory, isTrue);
      expect(memory.text, contains('- a'));
      for (final path in [
        p.join(tmp.path, 'data', 'databases.json'),
        file('.mcp.json').path,
        file(r'.claude\settings.json').path,
      ]) {
        final i = await answer(c, 'write', {'file_path': path, 'content': 'x'},
            Approval.declined);
        expect(i.status, ToolStatus.declined, reason: path);
        expect(File(path).existsSync(), isFalse, reason: path);
      }
      await answer(c, 'run', {'command': 'del "${tmp.path}/data/databases.json"'},
          Approval.declined);
    });

    test('a plan is shown, kept or accepted, and work begins with questions',
        () async {
      settings.set('autoBuilds', true);
      settings.set('autoEdits', true);
      final c = chat();
      await c.setMode(ClaudeMode.plan);
      final no = await answer(c, 'use ExitPlanMode', {'plan': '# Do it'},
          Approval.declined, before: (i) {
        expect(i.kind, ToolKind.plan);
        expect(i.canAlways, isFalse);
      });
      expect(no.status, ToolStatus.declined);
      expect(c.mode, ClaudeMode.plan);
      await answer(
          c, 'use ExitPlanMode', {'plan': '# Do it'}, Approval.once);
      expect(c.mode, ClaudeMode.ask);
      await answer(c, 'run', {'command': 'del x'}, Approval.declined);
    });
  });

  group('allowed for this chat', () {
    test('searches, pages of a site, and reading in a folder', () async {
      // Not in the user's temporary folder, which is never offered.
      final out = Directory(p.join('build', 'read_test')).absolute;
      Directory(p.join(out.path, 'in', 'deep')).createSync(recursive: true);
      Directory(p.join(out.path, '.keys')).createSync();
      for (final n in ['in/a.txt', 'in/deep/b.txt', 'c.txt', '.keys/k.txt']) {
        File(p.join(out.path, n)).writeAsStringSync('x');
      }
      addTearDown(() => out.deleteSync(recursive: true));
      String at(String n) => p.normalize(p.join(out.path, n));
      final c = chat();
      Future<void> asks(String tool, Map input, Approval a, String? label) =>
          answer(c, 'use $tool', input, a,
              before: (i) => expect((i.alwaysLabel, i.canAlways),
                  (label, label != null), reason: '$tool $input'));
      Future<void> goes(String tool, Map input) async => expect(
          (await use(c, tool, input)).approval, isNull,
          reason: '$tool $input');

      await asks('WebSearch', {'query': 'a'}, Approval.always,
          'Allow web searches in this chat');
      await goes('WebSearch', {'query': 'b'});
      await asks('WebFetch', {'url': 'https://a.test/1'}, Approval.always,
          'Allow pages of a.test in this chat');
      await goes('WebFetch', {'url': 'https://A.test/2'});
      await asks('WebFetch', {'url': 'https://b.a.test/'}, Approval.once,
          'Allow pages of b.a.test in this chat');
      await asks('WebFetch', {'url': 'https://a.test@b.test/'},
          Approval.declined, null);

      final label = 'Allow reading ${at('in')} in this chat';
      await asks('Read', {'file_path': at('in/a.txt')}, Approval.always, label);
      await goes('Read', {'file_path': at('in/deep/b.txt')});
      await goes('Grep', {'path': at('in'), 'pattern': 'x'});
      await goes('Glob', {'path': at('in'), 'pattern': '**/*.txt'});
      await asks('Read', {'file_path': at('c.txt')}, Approval.once,
          'Allow reading ${at('.')} in this chat');
      for (final (tool, input) in [
        ('Read', {'file_path': '${at('in')}/../.keys/k.txt'}),
        ('Read', {'file_path': at('.keys/k.txt')}),
        ('Glob', {'path': at('in'), 'pattern': '../**'}),
        ('Glob', {'path': at('in'), 'pattern': 'C:/Users/**'}),
        ('Read', {'file_path': file('../secret').path}),
        ('Read', {'file_path': r'C:\pagefile.sys'}),
        ('Task', {'description': 'x'}),
      ]) {
        await asks(tool, input, Approval.declined, null);
      }
      // Never for changes, and not in another chat.
      final edit = await answer(c, 'write',
          {'file_path': at('in/a.txt'), 'content': 'y'}, Approval.declined);
      expect(edit.canAlways, isFalse);
      await answer(chat(), 'use WebSearch', {'query': 'a'}, Approval.declined);
    });
  });

  test('a second folder is given, also when it is added later', () async {
    final api = Directory(p.join(tmp.path, 'api'))..createSync();
    final c = chat();
    await c.send('one');
    ws.add(api.path, home: p.join(tmp.path, 'home'));
    await c.send('two');
    final starts = [
      for (final l in log())
        if (l['args'] != null) l['args'] as List,
    ];
    expect(starts, hasLength(2));
    expect(starts.first, isNot(contains('--add-dir')));
    expect(starts.last, containsAllInOrder(['--add-dir', ws.roots.last]));
    expect(starts.last, containsAllInOrder(['--resume', 's1']));
    final i = await answer(
        c,
        'write',
        {'file_path': p.join(ws.roots.last, 'x.cs'), 'content': 'x'},
        Approval.once,
        before: (i) => expect(i.title, 'Write api:/x.cs'));
    expect(i.canAlways, isTrue);
    expect(File(p.join(api.path, 'x.cs')).readAsStringSync(), 'x');
  });

  test('images go with a message and are kept with the chat', () async {
    final save = file('../chat.json');
    final png = Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 1, 2, 3]);
    final c = chat(save: save);
    await c.send('look', images: [ChatImage(png, 'png', '12-3.png')]);
    await c.send('', images: [ChatImage(png, 'png', '12-4.png')]);
    final [first, second] = prompts();
    expect(first, [
      {
        'type': 'image',
        'source': {
          'type': 'base64',
          'media_type': 'image/png',
          'data': base64Encode(png),
        },
      },
      {'type': 'text', 'text': 'look'},
    ]);
    expect(second, hasLength(1));
    c.close();
    final again = chat(save: save);
    final users = again.items.whereType<UserItem>().toList();
    expect(users.first.images.single.bytes, png);
    expect(users.last.images.single.name, '12-4.png');
    // One that is gone is left out, and nothing else is read.
    File(p.join(imagesOf(save).path, '12-3.png')).deleteSync();
    expect(loadImages(save, ['12-3.png', '12-4.png', '../chat.json', 7]),
        hasLength(1));
  });

  group('conversation', () {
    test('streams, keeps one process, and starts it safely', () async {
      final c = chat();
      await c.send('hello there');
      await c.send('more');
      expect(c.busy, isFalse);
      expect([for (final a in c.items.whereType<AssistantItem>()) a.text],
          ['You said hello there', 'You said more']);
      expect(c.items, hasLength(4));
      final starts = log().where((l) => l['args'] != null).toList();
      expect(starts, hasLength(1));
      final args = starts.single['args'] as List;
      expect(args, containsAllInOrder(['--permission-prompt-tool', 'stdio']));
      expect(args, containsAllInOrder(['--permission-mode', 'manual']));
      expect(args, isNot(contains('--bare')));
      expect(args.join(' '), isNot(contains('dangerously')));
      expect(
          (starts.single['env'] as List).where((e) =>
              '$e'.startsWith('ANTHROPIC_') || '$e'.startsWith('CLAUDE')),
          everyElement(
              isIn(['CLAUDE_CONFIG_DIR', 'CLAUDE_CODE_GIT_BASH_PATH'])));
    });

    test('bad lines and unknown messages are passed over', () async {
      final c = chat();
      await c.send('bad');
      expect(lastText(c), 'Still fine: ümlaut ✓');
      expect(c.items.whereType<NoticeItem>(), isEmpty);
      await until(() => log().any((l) => l['type'] == 'control_response'));
      expect(log().last['response']['subtype'], 'error');
    });

    test('work of helpers stays quiet', () async {
      final c = chat();
      await c.send('helper');
      final t = c.items.whereType<ToolItem>().single;
      expect(t.result, 'found it');
      expect(t.status, ToolStatus.done);
    });

    test('stop interrupts, and the chat goes on', () async {
      final c = chat();
      final turn = c.send('slow');
      await until(() => c.items.last is AssistantItem && lastText(c).isNotEmpty);
      c.stop();
      await turn;
      expect(notice(c).text, 'Stopped.');
      expect(notice(c).error, isFalse);
      await c.send('hi');
      expect(lastText(c), 'You said hi');
      expect(log().where((l) => l['args'] != null), hasLength(1));
    });

    test('stop works when Claude Code does not listen', () async {
      final c = chat();
      final turn = c.send('slow deaf');
      await until(() => c.items.last is AssistantItem && lastText(c).isNotEmpty);
      c.stop();
      await turn;
      expect(notice(c).text, 'Stopped.');
      await c.send('hi');
      expect(lastText(c), 'You said hi');
      expect(log().last, isNotNull);
      expect(log().lastWhere((l) => l['args'] != null)['args'],
          containsAllInOrder(['--resume', 's1']));
    });

    test('a crash is reported, and the chat can go on', () async {
      final c = chat();
      await c.send('crash');
      expect(notice(c).text, contains('it broke'));
      expect(notice(c).canContinue, isTrue);
      await c.resume();
      expect(lastText(c), 'You said Continue.');
    });

    test('an unsent message is sent on the next try', () async {
      config({'start': 'crash'});
      final c = chat();
      await c.send('hello');
      expect(notice(c).text, contains('cannot start today'));
      config({});
      await c.resume();
      expect(lastText(c), 'You said hello');
      expect(prompts(), ['hello']);
    });

    test('limits and connection errors are put plainly', () async {
      final c = chat();
      await c.send('fail 429 You have hit your limit');
      expect(notice(c).text, startsWith('Your Claude plan has reached a limit'));
      await c.send('fail - API Error: fetch failed');
      expect(notice(c).text, startsWith('Cannot reach Claude'));
      expect(c.block, isNull);
      await c.send('fail 401 Please run /login');
      expect(notice(c).text, contains('sign in again'));
      expect(c.block!.text, contains('sign-in to Claude has ended'));
      expect(c.block!.copy, contains('auth login'));
      await c.block!.onAction();
      // As it is when the sign-in has run out.
      await c.send('fail - Failed to authenticate: this login reached its time '
          'limit. Run `claude auth login`');
      expect(c.block!.copy, contains('auth login'));
      expect(c.busy, isFalse);
      await c.block!.onAction();
      await c.send('hi');
      expect(lastText(c), 'You said hi');
    });

    test('comes back after a restart', () async {
      final save = File(p.join(tmp.path, 'chats', 'c.json'));
      final a = chat(save: save);
      await a.send('hello');
      a.close();
      final b = chat(save: save);
      expect(b.items, hasLength(2));
      expect(b.title, 'hello');
      await b.send('again');
      expect(lastText(b), 'You said again');
      expect(log().lastWhere((l) => l['args'] != null)['args'],
          containsAllInOrder(['--resume', 's1']));
      expect(save.readAsStringSync(), isNot(contains('private@')));
      b.close();

      config({'resume': 'gone'});
      final c = chat(save: save);
      await c.send('third');
      expect(notice(c).text, contains('no longer has this conversation'));
      await c.resume();
      expect(lastText(c), 'You said third');
    });
  });

  group('before anything is sent', () {
    test('missing, signed out, and API keys', () async {
      final none = chat(find: () => null);
      await none.prepare();
      expect(none.block!.text, contains('not found'));
      await none.send('hello');
      expect(none.items, isEmpty);

      for (final (c, words) in [
        ({'auth': 'none'}, 'not signed in'),
        ({'auth': 'api_key'}, 'API key'),
        ({'auth': 'api_key_helper'}, 'API key'),
        ({'provider': 'bedrock'}, 'another provider'),
      ]) {
        config(c);
        final x = chat();
        await x.send('hello');
        expect(x.block!.text, contains(words));
        expect(x.block!.text, isNot(contains('private@')));
        expect(log(), isEmpty);
        config({});
        await x.block!.onAction();
        expect(x.block, isNull);
      }
    });

    test('an API key that only shows later stops the chat', () async {
      config({'key': 'ANTHROPIC_API_KEY'});
      final c = chat();
      await c.send('slow');
      expect(c.block!.text, contains('API key'));
      expect(notice(c).text, contains('Stopped'));
      expect(c.busy, isFalse);
    });

    test('project settings need trust, once', () async {
      file('.mcp.json').writeAsStringSync('{}');
      Directory(p.join(ws.root, '.claude')).createSync();
      file('.claude/settings.json').writeAsStringSync('{}');
      final c = chat();
      await c.prepare();
      expect(c.block!.text,
          allOf(contains('.mcp.json'), contains('settings.json')));
      await c.block!.onAction();
      expect(c.block, isNull);
      final d = chat();
      await d.prepare();
      expect(d.block, isNull);
      file('.claude/settings.local.json').writeAsStringSync('{}');
      await d.prepare();
      expect(d.block, isNotNull);
    });
  });

  group('approvals', () {
    test('an edit shows its diff and is applied', () async {
      ws.writeText('a.txt', 'one\ntwo\n');
      var changed = 0;
      final c = chat()..onFilesChanged = () => changed++;
      final t = await answer(
          c,
          'edit',
          {'file_path': file('a.txt').path, 'old_string': 'two', 'new_string': '2'},
          Approval.once, before: (t) {
        expect(t.change!.path, 'a.txt');
        expect(t.change!.before!.text, 'one\ntwo\n');
        expect(t.change!.after, 'one\n2\n');
      });
      expect(t.status, ToolStatus.done);
      expect(file('a.txt').readAsStringSync(), 'one\n2\n');
      expect(changed, greaterThan(0));
      expect(settings.autoApproveEdits, isFalse);
    });

    test('declining tells Claude, and changes nothing', () async {
      final c = chat();
      final t = await answer(c, 'write',
          {'file_path': file('n.txt').path, 'content': 'x'}, Approval.declined);
      expect(t.status, ToolStatus.declined);
      expect(file('n.txt').existsSync(), isFalse);
      expect(lastText(c), 'Not done.');
    });

    test('an edit is refused when the file changed meanwhile', () async {
      ws.writeText('a.txt', 'one');
      final c = chat();
      final t = await answer(c, 'write',
          {'file_path': file('a.txt').path, 'content': 'x'}, Approval.once,
          before: (_) => file('a.txt').writeAsStringSync('mine'));
      expect(t.status, ToolStatus.failed);
      expect(file('a.txt').readAsStringSync(), 'mine');
    });

    test('edits without asking stay inside the folder', () async {
      await settings.set('autoEdits', true);
      final c = chat();
      await c.send('write ${jsonEncode({
            'file_path': file('n.txt').path,
            'content': 'x',
          })}');
      expect(file('n.txt').readAsStringSync(), 'x');
      Directory(p.join(ws.root, '.git')).createSync();
      Directory(p.join(ws.root, '.claude')).createSync();
      for (final path in [
        p.join(tmp.path, 'outside.txt'),
        file('.git/config').path,
        file('.claude/settings.json').path,
        file('.mcp.json').path,
      ]) {
        final t = await answer(c, 'write', {'file_path': path, 'content': 'x'},
            Approval.declined);
        expect(t.canAlways, isFalse);
        expect(File(path).existsSync(), isFalse);
      }
      await answer(c, 'run', {'command': 'dir'}, Approval.declined);
    });

    test('an allowed command is allowed exactly, in this chat only', () async {
      final c = chat();
      await answer(c, 'run', {'command': 'dir'}, Approval.always);
      await c.send('run ${jsonEncode({'command': 'dir'})}');
      expect(c.items.whereType<ToolItem>().last.status, ToolStatus.done);
      await answer(c, 'run', {'command': 'dir /s'}, Approval.declined);
      await answer(chat(), 'run', {'command': 'dir'}, Approval.declined);
    });

    test('listed build commands run without asking, while that is on', () async {
      final c = chat();
      Future<ToolItem> run(Map input, {String kind = 'run'}) async {
        await c.send('$kind ${jsonEncode(input)}');
        return c.items.whereType<ToolItem>().last;
      }

      Future<void> asks(Map input) async {
        final t = await answer(c, 'run', input, Approval.declined);
        expect(t.unasked, isFalse);
      }

      await asks({'command': 'dotnet build'});
      await settings.set('autoBuilds', true);
      final t = await run({
        'command': 'dotnet build -c Release',
        'description': 'Build',
        'dangerouslyDisableSandbox': false,
        'cwd': ws.root,
      });
      expect(t.status, ToolStatus.done);
      expect(t.unasked, isTrue);
      expect(settings.autoApproveEdits, isFalse);
      for (final input in [
        {'command': 'dotnet build && del x'},
        {'command': r'dotnet build ..\x'},
        {'command': 'dotnet run'},
        {'command': 'dotnet build', 'dangerouslyDisableSandbox': true},
        {'command': 'dotnet build', 'cwd': tmp.path},
        {'command': 'dotnet build', 'something_new': 1},
      ]) {
        await asks(input);
      }
      // Other tools still ask.
      await answer(c, 'write',
          {'file_path': file('n.txt').path, 'content': 'x'}, Approval.declined);
      await settings.set('buildCommands', <String>[]);
      await asks({'command': 'dotnet build'});
      await settings.set('buildCommands', ['npm test']);
      expect((await run({'command': 'npm test'})).unasked, isTrue);

      // Switched off in the middle of a run.
      final turn = c.send('run ${jsonEncode({'command': 'dir'})}');
      await until(() => c.waiting);
      await settings.set('autoBuilds', false);
      c.answer(c.items.whereType<ToolItem>().last, Approval.declined);
      await turn;
      await asks({'command': 'npm test'});
    });

    test('a command can be added to the list from its question', () async {
      final c = chat();
      // On the list, but the switch is off.
      await answer(c, 'run', {'command': 'dotnet build'}, Approval.declined,
          before: (t) => expect(t.listLine, isNull));
      var t = await answer(c, 'run', {'command': 'npm test'}, Approval.listed,
          before: (t) => expect(t.listLine, 'npm test'));
      expect(t.status, ToolStatus.done);
      expect(t.note, allOf(contains('Added'), contains('Turn on')));
      expect(settings.autoRunBuilds, isFalse);
      expect(settings.buildCommands, [...defaultBuildCommands, 'npm test']);
      await settings.addBuildCommand('npm test');
      expect(settings.buildCommands, hasLength(defaultBuildCommands.length + 1));

      await settings.set('autoBuilds', true);
      t = await answer(c, 'run', {'command': 'a && b'}, Approval.listed,
          before: (t) => expect(t.listLine, '= a && b'));
      expect(t.note, 'Added to the command list.');
      await c.send('run ${jsonEncode({'command': 'a && b'})}');
      expect(c.items.whereType<ToolItem>().last.unasked, isTrue);
      for (final input in [
        {'command': 'a && b', 'dangerouslyDisableSandbox': true},
        {'command': 'a && b', 'cwd': tmp.path},
        {'command': 'a\nb'},
      ]) {
        await answer(c, 'run', input, Approval.declined,
            before: (t) => expect(t.listLine, isNull));
      }
      await answer(c, 'run', {'command': 'a && b && c'}, Approval.declined);
    });

    test('questions send the answers back', () async {
      final c = chat();
      final input = {
        'questions': [
          {
            'question': 'Which?',
            'header': 'Pick',
            'multiSelect': false,
            'options': [
              {'label': 'A', 'description': 'first'},
              {'label': 'B', 'description': 'second'},
            ],
          },
        ],
      };
      await answer(c, 'ask', input, Approval.once, before: (t) {
        expect(t.questions.single.options.last.label, 'B');
        t.answers = {'Which?': 'B'};
      });
      final sent = log().lastWhere((l) => l['type'] == 'control_response');
      expect(sent['response']['response']['updatedInput'],
          {...input, 'answers': {'Which?': 'B'}});
    });

    test('withdrawn and interrupted requests are closed', () async {
      final c = chat();
      await c.send('withdraw');
      expect(c.waiting, isFalse);
      expect(c.items.whereType<ToolItem>().single.status, ToolStatus.declined);
      expect(log().where((l) => l['type'] == 'control_response'), isEmpty);
      final turn = c.send('run ${jsonEncode({'command': 'dir'})}');
      await until(() => c.waiting);
      c.stop();
      await turn;
      expect(c.waiting, isFalse);
      expect(notice(c).text, 'Stopped.');
    });
  });

  group('memory', () {
    // Not called "memory", so that a path in a message does not count.
    late Memory memory;
    setUp(() {
      memory = Memory(File(p.join(tmp.path, 'data', 'notes.md')));
      memory.write('# Memory\n\n- one\n');
    });
    List<List> starts() => [
          for (final l in log())
            if (l['args'] != null) l['args'] as List,
        ];
    String told(List args) =>
        args[args.indexOf('--append-system-prompt') + 1] as String;

    test('Claude gets it, and gets it again when it changed', () async {
      final c = chat(memory: memory);
      await c.send('hello');
      expect(told(starts().single),
          allOf(contains('- one'), contains(memory.file.path)));
      expect(starts().single,
          containsAllInOrder(['--system-prompt-snapshot', 'off']));
      await c.send('more');
      expect(starts(), hasLength(1));
      memory.change((now) => Memory.adding(now, 'two "quoted" \\ ü'));
      await c.send('again');
      expect(lastText(c), 'You said again');
      expect(starts(), hasLength(2));
      expect(told(starts().last), contains('- two "quoted" \\ ü'));
      expect(starts().last, containsAllInOrder(['--resume', 's1']));
      expect(c.items.whereType<NoticeItem>(), isEmpty);
    });

    test('asks, unless the user spoke of it', () async {
      await settings.set('autoEdits', true);
      final c = chat(memory: memory);
      final input = {
        'file_path': memory.file.path,
        'old_string': '- one',
        'new_string': '- one\n- two',
      };
      var t = await answer(c, 'edit', input, Approval.declined, before: (t) {
        expect(t.title, 'Save to memory: two');
        expect(t.canAlways, isFalse);
      });
      expect(memory.text, isNot(contains('two')));
      await c.send('edit ${jsonEncode(input)}\nplease remember two');
      t = c.items.whereType<ToolItem>().last;
      expect(t.status, ToolStatus.done);
      expect(memory.text, contains('- two'));
      expect(memory.backup.readAsStringSync(), isNot(contains('two')));
      // Claude made the change itself, so it is not started again.
      await c.send('hello');
      expect(starts(), hasLength(1));

      expect(c.canUndo(t), isTrue);
      expect(c.undo(t), isNull);
      expect(memory.text, '# Memory\n\n- one\n');
      await c.send('hello');
      expect(starts(), hasLength(2));

      // Reading it needs no question; other files outside still do.
      await c.send('read ${jsonEncode({'file_path': memory.file.path})}');
      expect(c.items.whereType<ToolItem>().last.status, ToolStatus.done);
      final other = p.join(tmp.path, 'data', 'other.md');
      await answer(c, 'read', {'file_path': other}, Approval.declined);
      final turn = c.send('write ${jsonEncode({
            'file_path': other,
            'content': 'x',
          })}\nremember this');
      await until(() => c.waiting);
      c.answer(c.items.whereType<ToolItem>().last, Approval.declined);
      await turn;
      expect(File(other).existsSync(), isFalse);
      // The word counts only in the latest message.
      await answer(c, 'edit', input, Approval.declined);
    });

    test('a path that only leads there counts as the file', () async {
      final round = p.join(tmp.path, 'data', 'x', '..', 'NOTES.md');
      expect(memory.isAt(round), Platform.isWindows);
      expect(memory.isAt('notes.md'), isFalse);
      final c = chat(memory: memory);
      await answer(
          c, 'write', {'file_path': round, 'content': 'x'}, Approval.declined,
          before: (t) => expect(t.memory, Platform.isWindows));
    });
  });

  test('finds Claude Code in the usual places, in order', () {
    final home = p.join(tmp.path, 'home');
    final roaming = p.join(home, 'roaming');
    final bin = p.join(tmp.path, 'bin');
    final env = {'USERPROFILE': home, 'APPDATA': roaming, 'PATH': '.;$bin'};
    String make(List<String> parts) {
      final f = File(p.joinAll(parts))..createSync(recursive: true);
      return f.path;
    }

    ClaudeProgram? find() => ClaudeProgram.find(environment: env);
    String ext(String editor, String v) => make([
          home, editor, 'extensions', 'anthropic.claude-code-$v-win32-x64',
          'resources', 'native-binary', 'claude.exe',
        ]);
    expect(find(), isNull);
    ext('.vscode', '2.1.99');
    final newest = ext('.antigravity-ide', '2.1.358');
    make([home, '.vscode', 'extensions', 'evil.claude-code-9.9.9', 'claude.exe']);
    expect(find()!.exe, newest);

    make([roaming, 'npm', 'claude.cmd']);
    final cli = make([
      roaming, 'npm', 'node_modules', '@anthropic-ai', 'claude-code', 'cli.js',
    ]);
    final node = make([bin, 'node.exe']);
    expect(find()!.exe, node);
    expect(find()!.prefix, [cli]);

    final local = make([home, '.local', 'bin', 'claude.exe']);
    expect(find()!.exe, local);
    final onPath = make([bin, 'claude.exe']);
    expect(find()!.exe, onPath);
    expect(ClaudeProgram.find(chosen: '"$newest"', environment: env)!.exe,
        newest);
    expect(ClaudeProgram.find(chosen: 'C:\\no.exe', environment: env), isNull);
  }, testOn: 'windows');

  test('the environment has no keys or traces of other sessions', () {
    expect(
        ClaudeProgram.environment({
          'PATH': 'x',
          'ANTHROPIC_API_KEY': 'k',
          'anthropic_auth_token': 'k',
          'CLAUDECODE': '1',
          'CLAUDE_CODE_USE_BEDROCK': '1',
          'CLAUDE_CONFIG_DIR': 'd',
        }),
        {'PATH': 'x', 'CLAUDE_CONFIG_DIR': 'd'});
  });
}
