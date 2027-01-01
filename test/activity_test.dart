import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:dats_coding/core/activity.dart';
import 'package:dats_coding/core/agent.dart';
import 'package:dats_coding/core/animations.dart';
import 'package:dats_coding/core/claude_chat.dart';
import 'package:dats_coding/core/claude_program.dart';
import 'package:dats_coding/core/command.dart';
import 'package:dats_coding/core/lm_client.dart';
import 'package:dats_coding/core/settings.dart';
import 'package:dats_coding/core/workspace.dart';
import 'package:dats_coding/ui/activity_line.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'chat_tabs_test.dart' show StubChat;
import 'fake_server.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  late Workspace ws;
  late Settings settings;
  var now = DateTime(2027);
  void pass(int seconds) => now = now.add(Duration(seconds: seconds));

  setUp(() async {
    HttpOverrides.global = null;
    windowsAnimates = true;
    tmp = Directory.systemTemp.createTempSync('dats');
    ws = Workspace(tmp.path);
    SharedPreferences.setMockInitialValues({});
    settings = Settings(await SharedPreferences.getInstance());
  });
  tearDown(() async {
    Activity.clock = DateTime.now;
    for (var i = 0;; i++) {
      try {
        return tmp.deleteSync(recursive: true);
      } on FileSystemException {
        if (i == 50) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  });

  /// Everything that [work] says until [done], each once in a row.
  Future<List<String>> watch(Activity work, Future<void> done) async {
    final said = <String>[];
    void look() {
      final s = [work.doing, work.amount, work.detail]
          .where((x) => x.isNotEmpty)
          .join(' | ');
      if (s.isNotEmpty && s != said.lastOrNull) said.add(s);
    }

    final timer =
        Timer.periodic(const Duration(milliseconds: 5), (_) => look());
    await done;
    timer.cancel();
    return said;
  }

  test('time, and honest when quiet', () {
    Activity.clock = () => now;
    final a = Activity()..begin('Thinking');
    expect(a.time, '0:00');
    pass(29);
    expect(a.quiet, '');
    pass(16);
    expect(a.time, '0:45');
    expect(a.quiet, 'No news for 0:45');
    a.alive = 'still connected';
    expect(a.quiet, 'No news for 0:45, still connected');
    a.seen();
    expect(a.quiet, '');
    expect(a.time, '0:45');
    pass(3600);
    expect(a.time, '1:00:45');
    a.output('one\n\x1b[32mtwo\x1b[0m 10%\r20%\r\n\n');
    expect(a.detail, '20%');
    a.now('Writing');
    expect(a.detail, '');
    a.end();
    expect([a.time, a.quiet, a.doing], everyElement(''));
  });

  test('what is being written, from half a tool call', () {
    String short(String s) => s;
    expect(writing('run_command', '{"comm', short),
        ('Preparing the next step', ''));
    expect(writing('Write', '', short), ('Writing a file', ''));
    expect(writing('Write', '{"file_path":"a', short), ('Writing a file', ''));
    final whole = jsonEncode({'file_path': r'C:\x\a.dart', 'content': 'a\n"b"\\n\nc'});
    expect(writing('Write', whole, short), (r'Writing C:\x\a.dart', '3 lines'));
    expect(writing('edit_file',
            '{"path":"b.txt","old_text":"1\\n2\\n3","new_text":"x', short),
        ('Writing b.txt', '1 line'));
  });

  test('steps in plain words', () {
    String doing(String name, Map<String, dynamic> args, [String? title]) =>
        toolDoing(ToolItem(name, args, title: title));
    expect(doing('run_command', {'command': 'flutter build apk\nmore'}),
        'Running flutter build apk');
    expect(doing('read_file', {'path': 'a'}), 'Reading a');
    expect(doing('WebSearch', {}, 'Search the web for "x"'),
        'Searching the web for "x"');
    expect(doing('Task', {}, 'Helper: look'), 'Helper: look');
    expect(doing('other', {}), 'Working on: other');
  });

  group('a local chat', () {
    late FakeServer server;
    setUp(() async => server = await FakeServer.start());
    tearDown(() => server.close());
    Agent agent({bool loaded = true}) => Agent(
        workspace: ws,
        settings: settings,
        client: () => LmClient(server.url),
        model: () => LmModel(id: 'm', loaded: loaded, contextLength: 32768));

    test('tells each phase and then nothing', () async {
      await settings.set('autoEdits', true);
      const command = 'Write-Output "one line"; Start-Sleep 1';
      server.replies.addAll([
        [
          FakeServer.thinking('hm'),
          ...FakeServer.call(0, 'c1', 'run_command', {'command': command}),
          FakeServer.finish('tool_calls'),
        ],
        [FakeServer.text('Done.'), FakeServer.finish('stop')],
      ]);
      final a = agent();
      final asked = Completer<void>();
      a.addListener(() {
        if (a.waiting && !asked.isCompleted) asked.complete();
      });
      final turn = a.send('go');
      expect(a.work.doing, 'Reading your message');
      await asked.future;
      a.answer(a.items.whereType<ToolItem>().last, Approval.once);
      final said = await watch(a.work, turn);
      expect(said, containsAllInOrder([
        'Running $command',
        'Running $command | one line',
      ]));
      expect(a.work.doing, '');
      expect(a.busy, isFalse);
      expect(jsonEncode(a.export()), isNot(contains('Running')));
    });

    test('thinking, writing a file, and the answer', () async {
      server.hang = true;
      Future<Activity> after(List<Map<String, dynamic>> chunks) async {
        server.replies.add(chunks);
        final a = agent();
        unawaited(a.send('go'));
        addTearDown(a.stop);
        for (var i = 0; i < 100; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          if (a.work.doing != 'Reading your message') break;
        }
        return a.work;
      }

      expect((await after([FakeServer.thinking('hm')])).doing, 'Thinking');
      expect((await after([FakeServer.text('Hi')])).doing, 'Writing the answer');
      final w = await after([
        {
          'choices': [
            {
              'index': 0,
              'delta': {
                'tool_calls': [
                  {
                    'index': 0,
                    'id': 'c',
                    'function': {
                      'name': 'write_file',
                      'arguments': r'{"path":"a.txt","content":"1\n2\n3',
                    },
                  },
                ],
              },
            },
          ],
        },
      ]);
      expect((w.doing, w.amount), ('Writing a.txt', '3 lines'));
      final a = agent(loaded: false);
      server.replies.add([]);
      unawaited(a.send('go'));
      expect(a.work.doing, contains('was not loaded'));
      a.stop();
      expect(a.work.doing, 'Stopping');
    });

    test('a silent server is looked after, and a lost one ends it', () async {
      server
        ..hang = true
        ..replies.add([FakeServer.thinking('hm')]);
      final said = <bool>[];
      final turn = LmClient(server.url).chat(
          model: 'm',
          messages: [],
          cancel: Completer<void>().future,
          onQuiet: said.add,
          watch: const Duration(milliseconds: 60));
      final failed = expectLater(
          turn,
          throwsA(isA<LmException>().having((e) => e.message, 'message',
              contains('Nothing answers'))));
      while (said.length < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(said, [true, true]);
      // It takes no more connections, and the old one stays silent.
      await server.leave();
      await failed;
      expect(said.where((x) => !x), hasLength(3));
    });
  });

  test('a command passes on its output', () async {
    final got = StringBuffer();
    final out = await runCommand('echo hello', ws.root,
        cancel: Completer<void>().future, onOutput: got.write);
    expect(out, contains('hello'));
    expect('$got', contains('hello'));
  });

  test('a Claude chat tells each phase, and when the program ends', () async {
    final dart = p.join(Platform.environment['FLUTTER_ROOT']!, 'bin', 'cache',
        'dart-sdk', 'bin', Platform.isWindows ? 'dart.exe' : 'dart');
    final c = ClaudeChat(
        workspace: ws,
        settings: settings,
        find: () => ClaudeProgram(dart, [p.absolute('test/fake_claude.dart')]),
        stopWait: const Duration(milliseconds: 500));
    addTearDown(c.close);
    final said = await watch(c.work, c.send('phases'));
    expect(said, containsAllInOrder([
      'Starting Claude Code',
      'Shortening the earlier part of this chat',
      'Claude is not answering. Trying again | 2 of 10',
      'Waiting for Claude',
      'Thinking',
      'Writing a file',
      'Writing lib/a.dart | 3 lines',
      'Helper: look around',
      'Helper: look around | Read x.txt',
      'Waiting for Claude',
      'Writing the answer',
    ]));
    expect(c.work.doing, '');
    await c.send('crash');
    expect(c.busy, isFalse);
    expect(c.work.doing, '');
    expect(c.items.whereType<NoticeItem>().last.error, isTrue);
  });

  group('the line', () {
    late StubChat chat;
    Future<void> show(WidgetTester t, {bool still = false}) async {
      Activity.clock = () => now;
      chat = StubChat(ws)..busy = true;
      chat.work.begin('Reading your message');
      await t.pumpWidget(MaterialApp(
          home: MediaQuery(
              data: MediaQueryData(disableAnimations: still),
              child: Material(child: ActivityLine(chat)))));
    }

    Future<void> tick(WidgetTester t, int seconds) async {
      pass(seconds);
      await t.pump(const Duration(milliseconds: 400));
    }

    List<Color?> dots(WidgetTester t) => [
          for (final c in t.widgetList<Container>(find.byType(Container)))
            (c.decoration as BoxDecoration?)?.color,
        ];

    testWidgets('moves, counts, and is read out only when it changes',
        (t) async {
      final semantics = t.ensureSemantics();
      await show(t);
      String label() =>
          t.getSemantics(find.byType(ActivityLine)).label;
      expect(find.text('Reading your message…'), findsOne);
      final before = dots(t), read = label();
      await tick(t, 12);
      expect(find.textContaining('0:12'), findsOne);
      expect(dots(t), isNot(before));
      expect(label(), read);
      await tick(t, 20);
      expect(find.text('No news for 0:32'), findsOne);
      chat.work.alive = 'still connected';
      await tick(t, 1);
      expect(find.text('No news for 0:33, still connected'), findsOne);
      expect(label(), isNot(contains('0:33')));
      chat.work.now('Writing a.dart', amount: '210 lines');
      await tick(t, 0);
      expect(find.text('Writing a.dart…'), findsOne);
      expect(find.textContaining('210 lines'), findsOne);
      expect(find.textContaining('No news'), findsNothing);
      semantics.dispose();
    });

    testWidgets('stands still while the user is asked, or without animations',
        (t) async {
      await show(t, still: true);
      final before = dots(t);
      await tick(t, 1);
      expect(dots(t), before);
      chat.items.add(ToolItem('x', {})..status = ToolStatus.waiting);
      await tick(t, 100);
      expect(find.text('Waiting for your answer'), findsOne);
      expect(find.byIcon(Icons.front_hand_outlined), findsOne);
      expect(find.textContaining('No news'), findsNothing);
      expect(dots(t), isEmpty);
    });
  });
}
