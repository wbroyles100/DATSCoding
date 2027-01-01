import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:dats_coding/app_state.dart';
import 'package:dats_coding/core/agent.dart';
import 'package:dats_coding/core/images.dart';
import 'package:dats_coding/core/settings.dart';
import 'package:dats_coding/core/workspace.dart';
import 'package:dats_coding/main.dart';
import 'package:dats_coding/ui/chat.dart';
import 'package:dats_coding/ui/tab_strip.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// A chat that is moved by hand.
class StubChat extends ChatSession {
  StubChat(this.workspace);
  @override
  final Workspace workspace;
  @override
  final List<ChatItem> items = [];
  @override
  bool busy = false;
  @override
  String get hint => 'hint';
  @override
  String get status => 'status';
  @override
  String get kind => 'claude';
  @override
  String get emptyTitle => 'Claude';
  @override
  ChatBlock? block;
  @override
  Future<void> send(String text, {List<ChatImage> images = const []}) async =>
      items.add(UserItem(text, images));
  @override
  Future<void> resume() async {}
  @override
  void stop() => busy = false;
  void changed() => notifyListeners();
}

void main() {
  late Directory tmp;
  late Directory data;
  late AppState state;

  Future<AppState> start() async {
    final s = AppState(Settings(await SharedPreferences.getInstance()),
        dataDir: data, findClaude: () => null);
    await s.openFolder(p.join(tmp.path, 'proj'));
    return s;
  }

  List<String> names() => [
        for (final f in data.listSync()) p.basename(f.path),
      ]..sort();

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('dats');
    Directory(p.join(tmp.path, 'proj')).createSync();
    data = Directory(p.join(tmp.path, 'chats'))..createSync();
    SharedPreferences.setMockInitialValues({});
    state = await start();
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<void> say(ChatSession c, String text) async {
    // Ends at once with an error, as there is no server, but it is saved.
    (c as Agent).history.add({'role': 'user', 'content': text});
    c.items.add(UserItem(text));
  }

  /// The file that the version without tabs would have used.
  File oldFile() {
    state.newChat('local');
    final tabs = names().singleWhere((n) => n.endsWith('.tabs'));
    File(p.join(data.path, tabs)).deleteSync();
    return File(p.join(data.path, '${p.basenameWithoutExtension(tabs)}.json'));
  }

  test('the one chat from before becomes the first tab', () async {
    final old = oldFile();
    final text = jsonEncode({
      'folder': 'x',
      'messages': [
        {'role': 'user', 'content': 'from before\nmore'},
        {'role': 'assistant', 'content': 'yes'},
      ],
    });
    old.writeAsStringSync(text);
    var s = await start();
    expect(s.chats.single.title, 'from before');
    expect(old.readAsStringSync(), text);
    s.newChat('claude');
    s.newChat('local');
    s.selectChat(s.chats[1]);
    expect(old.readAsStringSync(), text);
    s = await start();
    expect([for (final c in s.chats) c.kind], ['local', 'claude', 'local']);
    expect(s.chat, s.chats[1]);
    expect(s.chats.first.items, hasLength(2));

    // Even a damaged list does not lose it.
    final tabs = names().singleWhere((n) => n.endsWith('.tabs'));
    File(p.join(data.path, tabs)).writeAsStringSync('{"tabs": [');
    s = await start();
    expect(s.chats.map((c) => c.title), contains('from before'));

    // Once closed, it is gone for good.
    s.closeChat(s.chats.firstWhere((c) => c.items.isNotEmpty));
    expect(old.existsSync(), isFalse);
    s = await start();
    expect(s.chats.expand((c) => c.items), isEmpty);
  });

  test('close goes to a neighbour, and one tab always stays', () async {
    final first = state.chat!;
    state.newChat('claude');
    state.newChat('local');
    final [_, b, c] = [...state.chats];
    expect(state.chat, c);
    state.selectChat(b);
    state.closeChat(b);
    expect(state.chat, c);
    state.closeChat(c);
    expect(state.chat, first);
    state.closeChat(first);
    expect(state.chats, hasLength(1));
    expect(state.chat, isNot(first));
    expect(first.closed, isTrue);
  });

  group('window', () {
    Future<StubChat> show(WidgetTester t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1400, 900);
      addTearDown(t.view.reset);
      final c = StubChat(state.workspace!);
      state.chats
        ..clear()
        ..add(c);
      state.chat = c;
      await t.pumpWidget(DatsCodingApp(state));
      await t.pumpAndSettle();
      return c;
    }

    Future<void> choose(WidgetTester t, String what) async {
      await t.tap(find.text('New chat').first);
      await t.pumpAndSettle();
      await t.tap(find.text(what));
      await t.pumpAndSettle();
    }

    Finder inTabs(Finder f) =>
        find.descendant(of: find.byType(TabStrip<ChatSession>), matching: f);

    testWidgets('new chats open in tabs and drafts are kept', (t) async {
      await t.pumpWidget(DatsCodingApp(state));
      await t.pumpAndSettle();
      await t.enterText(find.byType(EditableText), 'draft');
      await choose(t, 'Claude (runs Claude Code)');
      expect(state.chats, hasLength(2));
      expect(state.chat!.kind, 'claude');
      expect(find.textContaining('was not found on this PC'), findsOneWidget);
      expect(find.text('Check again'), findsOneWidget);
      expect(find.text('draft'), findsNothing);
      await t.tap(inTabs(find.text('New chat')));
      await t.pumpAndSettle();
      expect(find.text('draft'), findsOneWidget);
      await choose(t, 'Local model');
      expect(state.chats, hasLength(3));

      // An empty chat closes without a question; others ask.
      await t.tap(inTabs(find.byIcon(Icons.close)).last);
      await t.pumpAndSettle();
      expect(state.chats, hasLength(2));
      await say(state.chats.first, 'keep me');
      state.selectChat(state.chats.first);
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('close keep me')));
      await t.pumpAndSettle();
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(state.chats, hasLength(2));
      await t.tap(find.byKey(const ValueKey('close keep me')));
      await t.pumpAndSettle();
      await t.tap(find.text('Close chat'));
      await t.pumpAndSettle();
      expect(state.chats.single.kind, 'claude');
    });

    testWidgets('a chat that finished in the background has a mark', (t) async {
      final c = await show(t);
      final done = find.byIcon(Icons.check_circle_outline);
      void work(bool on) {
        c.busy = on;
        c.changed();
      }

      state.noteWhenDone(c);
      // Not for the one in front.
      work(true);
      await t.pump();
      work(false);
      await t.pump();
      expect(inTabs(done), findsNothing);
      final front = state.chat!;
      state.newChat('local');
      await t.pump();
      work(true);
      await t.pump();
      expect(inTabs(done), findsNothing);
      work(false);
      await t.pump();
      expect(state.chat, isNot(same(front)));
      expect(inTabs(done), findsOneWidget);
      state.selectChat(front);
      await t.pumpAndSettle();
      expect(inTabs(done), findsNothing);
    });

    testWidgets('marks show work and questions; closing stops it', (t) async {
      final c = await show(t);
      expect(inTabs(find.byIcon(Icons.more_horiz)), findsNothing);
      c.items.add(UserItem('long work'));
      c.busy = true;
      c.changed();
      await t.pump();
      expect(inTabs(find.byIcon(Icons.more_horiz)), findsOneWidget);
      expect(inTabs(find.text('long work')), findsOneWidget);
      final item = ToolItem('WebFetch', {'url': 'https://x.test'},
          title: 'Open https://x.test')
        ..status = ToolStatus.waiting
        ..canAlways = false
        ..approval = Completer();
      c.items.add(item);
      c.changed();
      await t.pumpAndSettle();
      expect(inTabs(find.byIcon(Icons.front_hand_outlined)), findsOneWidget);
      expect(find.text('Allow'), findsOneWidget);
      expect(find.textContaining('allow this command'), findsNothing);
      expect(find.textContaining('"url": "https://x.test"'), findsOneWidget);
      await t.tap(find.text('Decline'));
      expect(await item.approval!.future, Approval.declined);
      await t.tap(find.byKey(const ValueKey('close long work')));
      await t.pumpAndSettle();
      await t.tap(find.text('Stop and close'));
      await t.pumpAndSettle();
      expect(c.closed, isTrue);
    });

    testWidgets('questions can be picked or written', (t) async {
      final c = await show(t);
      final item = ToolItem('AskUserQuestion', {},
          title: 'Question', kind: ToolKind.question)
        ..status = ToolStatus.waiting
        ..approval = Completer()
        ..questions = [
          Question('One?', [
            (label: 'A', description: 'first'),
            (label: 'B', description: 'second'),
          ]),
          Question('Many?', [
            (label: 'X', description: ''),
            (label: 'Y', description: ''),
          ], multiple: true),
        ];
      c.items.add(item);
      c.changed();
      await t.pumpAndSettle();
      FilledButton button() =>
          t.widget(find.widgetWithText(FilledButton, 'Answer'));
      expect(button().onPressed, isNull);
      await t.tap(find.text('A'));
      await t.tap(find.text('B'));
      await t.tap(find.text('X'));
      await t.enterText(
          find.descendant(
              of: find.byType(ChatPane), matching: find.byType(TextField)).at(1),
          'own');
      await t.pumpAndSettle();
      await t.tap(find.text('Answer'));
      expect(await item.approval!.future, Approval.once);
      expect(item.answers, {'One?': 'B', 'Many?': 'X, own'});
    });
  });
}
