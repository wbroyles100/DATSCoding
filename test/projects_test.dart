import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:dats_coding/app_state.dart' hide Link;
import 'package:dats_coding/core/agent.dart';
import 'package:dats_coding/core/build_commands.dart';
import 'package:dats_coding/core/clipboard.dart';
import 'package:dats_coding/core/images.dart';
import 'package:dats_coding/core/lm_client.dart';
import 'package:dats_coding/core/settings.dart';
import 'package:dats_coding/core/workspace.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'background_test.dart' show dartExe;
import 'fake_server.dart';
import 'pictures.dart';

void main() {
  late Directory tmp;
  late Workspace ws;
  late String api, home;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('dats');
    tmp = Directory(tmp.resolveSymbolicLinksSync());
    for (final n in ['app', 'api', 'home', 'secret']) {
      Directory(p.join(tmp.path, n)).createSync();
    }
    api = p.join(tmp.path, 'api');
    home = p.join(tmp.path, 'home');
    ws = Workspace(p.join(tmp.path, 'app'));
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() async {
    for (var i = 0;; i++) {
      try {
        return tmp.deleteSync(recursive: true);
      } on FileSystemException {
        if (i == 50) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  });
  final refused = throwsA(isA<ToolError>());

  group('two folders', () {
    test('have paths that cannot be mixed up', () async {
      expect(ws.add(api, home: home), 'api');
      ws.writeText('x.txt', 'one');
      ws.writeText('api:/x.txt', 'two');
      ws.writeText(r'API:\sub\y.txt', 'two too');
      expect(File(p.join(api, 'x.txt')).readAsStringSync(), 'two');
      expect(ws.readText('x.txt').text, 'one');
      expect(ws.relative(p.join(api, 'sub', 'y.txt')), 'api:/sub/y.txt');
      expect(ws.relative(api), 'api:/');
      expect(ws.resolve('x.txt', from: api), p.join(api, 'x.txt'));
      expect(await ws.search('two'),
          stringContainsInOrder(['api:/sub/y.txt:1', 'api:/x.txt:1']));
      expect(await ws.search('two', path: 'api:/sub'),
          'api:/sub/y.txt:1: two too');
      expect(await ws.search('one'), 'x.txt:1: one');
      expect(ws.listFiles('api:/', 1), 'api:/sub/\napi:/x.txt');
      ws.remove('api');
      expect(() => ws.readText('api:/x.txt'), refused);
      expect(() => ws.resolve(p.join(api, 'x.txt')), refused);
      expect(File(p.join(api, 'x.txt')).existsSync(), isTrue);
    });

    test('are each protected', () async {
      ws.add(api, home: home);
      File(p.join(tmp.path, 'secret', 's.txt')).writeAsStringSync('s');
      for (final root in [ws.root, api]) {
        final r = await Process.run('cmd', [
          '/c', 'mklink', '/J', p.join(root, 'out'), p.join(tmp.path, 'secret'),
        ]);
        expect(r.exitCode, 0);
        Directory(p.join(root, '.git')).createSync();
      }
      for (final bad in [
        '../secret/s.txt', 'api:/../secret/s.txt', 'api:/a/../../secret/s.txt',
        'out/s.txt', 'api:/out/s.txt', 'api:/out/new.txt', 'other:/x',
        p.join(tmp.path, 'secret', 's.txt'), p.join(api, 'out', 's.txt'),
        'api:C:/Windows/x', '${api}2/x',
      ]) {
        expect(() => ws.writeText(bad, 'x'), refused, reason: bad);
        expect(() => ws.readText(bad), refused, reason: bad);
      }
      expect(ws.resolve('api://server/share/x'),
          p.join(api, 'server', 'share', 'x'));
      expect(() => ws.writeText('api:/.git/config', 'x'), refused);
      expect(() => ws.writeText('api:/x:y', 'x'), refused);
      expect(File(p.join(tmp.path, 'secret', 's.txt')).readAsStringSync(), 's');
      // From one folder into the other is inside the project.
      expect(ws.resolve('../api/x'), p.join(api, 'x'));
    });

    test('must be projects, and apart from each other', () {
      String said(String folder) {
        try {
          ws.add(folder, home: home);
        } on ToolError catch (e) {
          return e.message;
        }
        fail('$folder was added');
      }

      expect(said(r'C:\'), contains('much more than a project'));
      expect(said(home), contains('much more than a project'));
      expect(said(tmp.path), contains('much more than a project'));
      expect(said(r'C:\Windows\System32'), contains('much more'));
      expect(said(ws.root), contains('already'));
      expect(said(p.join(tmp.path, 'none')), contains('Cannot open'));
      final inner = Directory(p.join(ws.root, 'lib'))..createSync();
      expect(said(inner.path), contains('already'));
      Directory(p.join(api, 'src')).createSync();
      ws.add(p.join(api, 'src'), home: home);
      expect(said(api), contains('contains'));
      // The same name twice.
      final other = Directory(p.join(tmp.path, 'home', 'src'))..createSync();
      expect(ws.add(other.path, home: home), 'src-2');
      final one = Directory(p.join(tmp.path, 'home', 'c'))..createSync();
      expect(ws.add(one.path, home: home), 'folder-c');
    });

    test('are remembered for the project, and removed from the list only',
        () async {
      // Tests run below the profile folder, but not in one.
      final data = Directory(p.join(tmp.path, 'chats'));
      Future<AppState> start() async {
        final s = AppState(Settings(await SharedPreferences.getInstance()),
            dataDir: data, findClaude: () => null);
        await s.openFolder(ws.root);
        return s;
      }

      File(p.join(api, 'x.txt')).writeAsStringSync('x');
      var s = await start();
      expect(s.addFolder(r'C:\'), isNotNull);
      expect(s.addFolder(api), isNull);
      s = await start();
      expect(s.workspace!.added, {'api': api});
      expect(s.openFile('api:/x.txt'), isNull);

      // A folder that is away for a while stays on the list.
      final away = Directory(api).renameSync('$api.away');
      s = await start();
      expect(s.workspace!.added, isEmpty);
      s.newChat('local');
      away.renameSync(api);
      s = await start();
      expect(s.workspace!.added, {'api': api});

      s.openFile('api:/x.txt');
      s.removeFolder('api');
      expect(s.files, isEmpty);
      expect((await start()).workspace!.added, isEmpty);
      expect(File(p.join(api, 'x.txt')).existsSync(), isTrue);
    });
  });

  test('a new folder needs a good name, and stays inside', () async {
    ws.add(api, home: home);
    final made = ws.newFolder(api, 'grün & 100%, (x)');
    expect(made, p.join(api, 'grün & 100%, (x)'));
    expect(Directory(made).existsSync(), isTrue);
    expect(Directory(ws.newFolder(ws.root, '.config')).existsSync(), isTrue);
    File(p.join(ws.root, 'File')).writeAsStringSync('keep');
    final r = await Process.run('cmd', [
      '/c', 'mklink', '/J', p.join(ws.root, 'out'), p.join(tmp.path, 'secret'),
    ]);
    expect(r.exitCode, 0);
    final before = Directory(ws.root).listSync().length;
    for (final bad in [
      '', ' ', '.', '..', 'a.', 'a ', 'a/b', r'a\b', r'..\x', 'a:b', 'C:', 'a*',
      'a?', '"a"', '<a>', 'a|b', 'a\tb', 'a\nb', 'CON', 'nul', 'Com1', 'lpt9',
      'COM\u00b9', 'aux.txt', 'con .x', '.git', '.GIT', 'x' * 256, 'file',
      'FILE', '.CONFIG', 'out',
    ]) {
      expect(() => ws.newFolder(ws.root, bad), refused, reason: '"$bad"');
    }
    expect(Directory(ws.root).listSync(), hasLength(before));
    expect(File(p.join(ws.root, 'File')).readAsStringSync(), 'keep');
    for (final parent in [
      p.join(ws.root, 'out'), p.join(tmp.path, 'secret'), tmp.path,
      p.join(ws.root, 'none'), p.join(ws.root, 'File'),
    ]) {
      expect(() => ws.newFolder(parent, 'x'), refused, reason: parent);
    }
    expect(Directory(p.join(tmp.path, 'secret')).listSync(), isEmpty);
    for (final good in ['console', 'com', 'COM10', 'build', ' a', 'x' * 100]) {
      expect(Directory(ws.newFolder(ws.root, good)).existsSync(), isTrue);
    }
  });

  group('local chat', () {
    late FakeServer server;
    late Settings settings;
    late Agent agent;
    LmModel? model = LmModel(id: 'm', loaded: true, contextLength: 32768, vision: true);

    setUp(() async {
      server = await FakeServer.start();
      settings = Settings(await SharedPreferences.getInstance());
      model = LmModel(id: 'm', loaded: true, contextLength: 32768, vision: true);
      ws.add(api, home: home);
      agent = Agent(
          workspace: ws,
          settings: settings,
          client: () => LmClient(server.url),
          model: () => model,
          saveFile: File(p.join(tmp.path, 'chat.json')));
    });
    tearDown(() async {
      agent.close();
      await server.close();
    });

    Future<ToolItem> call(String tool, Map args, {Approval? answer}) async {
      server.replies
        ..add([...FakeServer.call(0, 'c', tool, args), FakeServer.finish('tool_calls')])
        ..add([FakeServer.text('ok'), FakeServer.finish('stop')]);
      final turn = agent.send('go');
      while (agent.busy && !agent.waiting) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      final item = agent.items.whereType<ToolItem>().last;
      expect(agent.waiting, answer != null, reason: '$tool $args ${item.result}');
      if (answer != null) agent.answer(item, answer);
      await turn;
      return item;
    }

    test('edits, undoes, and runs commands in the second folder', () async {
      File(p.join(api, 'x.txt')).writeAsStringSync('old');
      final edit = await call('write_file',
          {'path': 'api:/x.txt', 'content': 'new'}, answer: Approval.once);
      expect(File(p.join(api, 'x.txt')).readAsStringSync(), 'new');
      expect(agent.undo(edit), isNull);
      expect(File(p.join(api, 'x.txt')).readAsStringSync(), 'old');
      final run = await call(
          'run_command', {'command': '(Get-Location).Path', 'folder': 'api:/'},
          answer: Approval.once);
      expect(run.result, contains(api));
      final bad = await call(
          'run_command', {'command': 'dir', 'folder': '../secret'});
      expect(bad.status, ToolStatus.failed);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('starts, reads, writes to, and stops a command', () async {
      File(p.join(api, 's.dart')).writeAsStringSync(r'''
import 'dart:convert';
import 'dart:io';
void main() async {
  print('Listening');
  await for (final s in stdin.transform(utf8.decoder)) {
    print('got ${jsonEncode(s)}');
  }
}
''');
      final start = await call('start_command',
          {'command': '& "$dartExe" s.dart', 'folder': 'api:/'},
          answer: Approval.once);
      expect(start.result, contains('is running'));
      expect(agent.running, hasLength(1));
      if (!start.result.contains('Listening')) {
        expect((await call('read_output', {'id': 1, 'wait_seconds': 20})).result,
            contains('Listening'));
      }
      final send = await call('send_input', {'id': 1, 'text': 'hello'},
          answer: Approval.once);
      expect('${send.result}${(await call('read_output', {'id': 1})).result}',
          contains('hello'));
      final no = await call('send_input', {'id': 1, 'text': 'x'},
          answer: Approval.declined);
      expect(no.status, ToolStatus.declined);
      expect((await call('stop_command', {'id': 1})).result,
          contains('was stopped'));
      expect(agent.running, isEmpty);
      expect((await call('stop_command', {'id': 9})).status, ToolStatus.failed);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('images go only to a model that can see', () async {
      final image = await prepareImage(await picture(20, 10));
      server.replies.add([FakeServer.text('red'), FakeServer.finish('stop')]);
      await agent.send('what?', images: [image]);
      final content = (server.requests.last['messages'] as List).last['content'];
      expect(content, [
        {'type': 'text', 'text': 'what?'},
        {
          'type': 'image_url',
          'image_url': {
            'url': 'data:image/png;base64,${base64Encode(image.bytes)}',
          },
        },
      ]);
      model = LmModel(id: 'm', loaded: true, contextLength: 32768);
      await agent.send('again', images: [image]);
      expect(server.requests, hasLength(1));
      expect((agent.items.last as NoticeItem).text, contains('cannot look at'));
      // The earlier one is not sent to it either.
      server.replies.add([FakeServer.text('a'), FakeServer.finish('stop')]);
      await agent.send('more');
      expect(jsonEncode(server.requests.last), isNot(contains('image_url')));
    });
  });

  test('the server says which models can see', () async {
    final server = await FakeServer.start();
    addTearDown(server.close);
    final all = await LmClient(server.url).listModels();
    expect({for (final m in all) m.id: m.vision},
        {'a/other': false, 'qwen/qwen4-35b-a3b': true});
  });

  group('the command list', () {
    Future<Settings> open(Map<String, Object> saved) async {
      SharedPreferences.setMockInitialValues(saved);
      return Settings(await SharedPreferences.getInstance());
    }

    test('gets the new lines once, and keeps the user\'s own', () async {
      expect((await open({})).buildCommands, defaultBuildCommands);
      final s = await open({
        'flutter.buildCommands': ['npm test', 'git log'],
      });
      expect(s.buildCommands.take(2), ['npm test', 'git log']);
      expect(s.buildCommands.toSet(), {'npm test', ...buildCommandsSince2});
      expect(s.buildCommands.where((l) => l == 'git log'), hasLength(1));
      // Lines that are taken out stay out, also after a restart.
      await s.setBuildCommands(['npm test']);
      expect(s.buildCommands, ['npm test']);
      expect(Settings(await SharedPreferences.getInstance()).buildCommands,
          ['npm test']);
      expect((await open({})).autoRunBuilds, isFalse);
    });

    test('git and the others only look', () {
      bool ok(String c) =>
          isBuildCommand(c, defaultBuildCommands, ws, bash: false) &&
          isBuildCommand(c, defaultBuildCommands, ws, bash: true);
      for (final c in [
        'git status --short', 'git diff --stat', 'git diff HEAD -- lib/a.dart',
        'git log --oneline -5', 'git log -n 3', 'git diff --cached',
        'git log --since=yesterday', 'adb devices -l', 'flutter devices',
      ]) {
        expect(ok(c), isTrue, reason: c);
      }
      for (final c in [
        'git diff --output=x', 'git diff --out=x', 'git diff --ext-diff',
        'git diff --ext', 'git log --textconv', 'git diff -O x',
        'git log --format=%x00', 'git diff --no-index a b', 'git diff ../x',
        'git -C .. status', 'git --exec-path=. status', 'git push',
        'git commit', 'git log --open-files-in-pager=x', 'adb shell', 'adb install x',
      ]) {
        expect(ok(c), isFalse, reason: c);
      }
    });
  });

  group('images', () {
    test('are sent as they are when small, and scaled when not', () async {
      final small = await picture(300, 200);
      expect((await prepareImage(small)).bytes, same(small));
      final big = await prepareImage(await picture(3000, 1500));
      expect(await imageSize(big.bytes), (1568, 784));
      expect(big.type, 'png');
      expect(big.name, matches(r'^[\d-]+\.png$'));
      // Other kinds are turned into one that models read.
      expect((await prepareImage(bmp)).type, 'png');
      final gifBytes = base64Decode(
          'R0lGODlhAQABAIAAAP8AAAAAACwAAAAAAQABAAACAkQBADs=');
      expect((await prepareImage(gifBytes)).type, 'gif');
      expect((await prepareImage(gifBytes, gif: false)).type, 'png');
    });

    test('that are damaged or something else are refused', () async {
      final good = await picture(300, 200);
      for (final bad in [
        Uint8List(0),
        utf8.encode('<svg/>'),
        Uint8List.sublistView(good, 0, 20),
        Uint8List.fromList([...good.take(8), 9, 9, 9, 9]),
      ]) {
        await expectLater(prepareImage(bad), refused);
      }
    });

    test('come from the clipboard and from dropped files', () async {
      final file = Uint8List.sublistView(bmp, 14);
      expect(bmpFromDib(file), bmp);
      expect(await imageSize(bmpFromDib(file)!), (2, 2));
      expect(bmpFromDib(Uint8List(10)), isNull);
      expect(bmpFromDib(Uint8List(60)..[0] = 200), isNull);
      final a = p.join(tmp.path, 'ä.bmp');
      File(a).writeAsBytesSync(bmp);
      final names = <int>[
        for (final c in '$a\x00C:\\none.png\x00\x00'.codeUnits) ...[c & 255, c >> 8],
      ];
      final drop = Uint8List.fromList(
          [20, 0, 0, 0, ...List.filled(12, 0), 1, 0, 0, 0, ...names]);
      expect(droppedPaths(drop), [a, r'C:\none.png']);
      expect(imageFiles(droppedPaths(drop)), [bmp]);
      expect(droppedPaths(Uint8List(4)), isEmpty);
    });
  });
}
