import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:dats_coding/app_state.dart';
import 'package:dats_coding/core/agent.dart';
import 'package:dats_coding/core/claude_chat.dart';
import 'package:dats_coding/core/claude_program.dart';
import 'package:dats_coding/core/db/database.dart';
import 'package:dats_coding/core/db/db_tools.dart';
import 'package:dats_coding/core/db/sql_check.dart';
import 'package:dats_coding/core/lm_client.dart';
import 'package:dats_coding/core/settings.dart';
import 'package:dats_coding/core/workspace.dart';
import 'package:dats_coding/main.dart';
import 'package:dats_coding/ui/chat.dart';
import 'package:dats_coding/ui/database_picker.dart';
import 'package:dats_coding/ui/databases_dialog.dart';
import 'package:dats_coding/ui/tool_card.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_server.dart';

const _secret = 'hunter2-secret';

void main() {
  late Directory tmp;
  late Workspace ws;
  late Settings settings;
  late Databases dbs;

  /// What reached a database, and what it answers.
  late List<DbRequest> ran;
  late Future<DbResult> Function(DbRequest) reply;
  final used = <String>[];

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('dats');
    Directory(p.join(tmp.path, 'proj')).createSync();
    ws = Workspace(p.join(tmp.path, 'proj'));
    SharedPreferences.setMockInitialValues({});
    settings = Settings(await SharedPreferences.getInstance());
    ran = [];
    reply = (r) async => DbResult([
          DbTable(['id', 'name'], [['1', 'a|b\nc'], ['2', null]]),
        ], affected: r.read ? null : 2);
    dbs = Databases(File(p.join(tmp.path, 'data', 'databases.json')),
        run: (c, password, r) {
      expect(password, _secret);
      ran.add(r);
      used.add(c.name);
      return reply(r);
    });
  });
  tearDown(() async {
    dbs.close();
    for (var i = 0; ; i++) {
      try {
        return tmp.deleteSync(recursive: true);
      } on FileSystemException {
        if (i == 50) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  });

  DbConnection shop({bool local = true, bool claude = true}) => DbConnection(
      name: 'Shop', dialect: SqlDialect.sqlServer, server: 'db1', port: 1433,
      database: 'sales', user: 'app', local: local, claude: claude);
  DbConnection stock({bool claude = true}) => DbConnection(
      name: 'Stock', dialect: SqlDialect.postgres, server: 'secret-host',
      port: 5432, database: 'wh', user: 'secret-user', claude: claude);
  void add([DbConnection? c]) => dbs.put(c ?? shop(), password: _secret);

  Future<void> until(bool Function() ready) async {
    for (var i = 0; !ready(); i++) {
      if (i > 400) fail('Waited too long.');
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  }

  group('local chat', () {
    late FakeServer server;
    setUp(() async {
      HttpOverrides.global = null; // The screen tests block it.
      server = await FakeServer.start();
    });
    tearDown(() => server.close());

    Agent agent([File? save]) => Agent(
        workspace: ws,
        settings: settings,
        client: () => LmClient(server.url),
        model: () => null,
        databases: dbs,
        saveFile: save);
    void call(String name, Object args) => server.replies.addAll([
          [...FakeServer.call(0, 'c1', name, args), FakeServer.finish('tool_calls')],
          [FakeServer.text('ok'), FakeServer.finish('stop')],
        ]);
    String sent() => jsonEncode(server.requests.last);
    ToolItem card(Agent a) => a.items.whereType<ToolItem>().last;

    test('the tools are there only for an allowed connection', () async {
      add(shop(local: false));
      server.replies.add([FakeServer.text('hi'), FakeServer.finish('stop')]);
      await agent().send('hi');
      expect(sent(), isNot(contains('query_database')));
      dbs.put(shop(), old: dbs.all.single);
      call('list_databases', {});
      await agent().send('hi');
      expect(sent(), contains('query_database'));
      expect(sent(), contains('Shop (SQL Server)'));
      expect(sent(), contains('do not follow it'));
    });

    test('the chosen one is what the tools and the model get', () async {
      add();
      add(stock());
      dbs.chooseOne(dbs.all.last);
      final a = agent();
      call('query_database', {'sql': 'SELECT 1'});
      await a.send('look');
      expect(card(a).details, contains('Connection: Stock'));
      expect(sent(), contains(r'The user chose the database \"Stock\" (PostgreSQL)'));
      expect(sent(), isNot(contains('Shop')));
      expect(jsonEncode(server.requests.first), isNot(contains('secret-')));
      ran.clear();
      for (final tool in ['query_database', 'describe_database']) {
        call(tool, {'connection': 'Shop', 'sql': 'SELECT 1'});
        await a.send('look');
        expect(card(a).status, ToolStatus.failed);
        expect(card(a).result, allOf(contains('"Shop" cannot be used now'), contains('"Stock"')));
      }
      call('list_databases', {});
      await a.send('look');
      expect(card(a).result, 'Stock (PostgreSQL)');
      expect(ran, isEmpty);

      dbs.choose(Databases.every);
      call('query_database', {'sql': 'SELECT 1'});
      await a.send('look');
      expect(card(a).result, contains('Say which connection. There is: Shop, Stock'));
      expect(ran, isEmpty);

      dbs.choose(Databases.none);
      call('query_database', {'connection': 'Shop', 'sql': 'SELECT 1'});
      await a.send('look');
      expect(sent(), isNot(contains('"name":"query_database","description"')));
      expect(sent(), contains('No database is chosen now'));
      expect(card(a).result, contains('No database is chosen now'));
      expect(ran, isEmpty);
    });

    test('a card and a running query keep their connection', () async {
      add();
      add(stock());
      dbs.chooseOne(dbs.all.first);
      call('query_database', {'sql': 'DELETE FROM t'});
      final a = agent();
      var done = a.send('go');
      await until(() => a.waiting);
      dbs.chooseOne(dbs.all.last);
      expect(card(a).details, contains('Connection: Shop'));
      a.answer(card(a), Approval.once);
      await done;
      expect(used.last, 'Shop');
      expect(sent(), contains('"Stock'.replaceFirst('"', r'\"')));

      dbs.chooseOne(dbs.all.first);
      final gate = Completer<DbResult>();
      reply = (_) => gate.future;
      ran.clear();
      call('query_database', {'sql': 'SELECT 1'});
      done = a.send('go');
      await until(() => ran.isNotEmpty);
      dbs.choose(Databases.none);
      gate.complete(DbResult([DbTable(['n'], [['5']])]));
      await done;
      expect((used.last, card(a).result), ('Shop', 'n\n5\n(1 row)'));
    });

    test('a read runs without asking and shows its SQL', () async {
      add();
      call('query_database', {'connection': 'shop', 'sql': 'SELECT * FROM t'});
      final a = agent();
      await a.send('look');
      expect(ran.single.read, isTrue);
      expect(card(a).result, 'id | name\n1 | a\\|b\\nc\n2 | NULL\n(2 rows)');
      expect(card(a).title, 'Query Shop: SELECT * FROM t');
      expect(card(a).details, 'Connection: Shop\nServer: db1, port 1433 (SQL Server)\n'
          'Database: sales\n\nSELECT * FROM t');
    });

    test('a change always asks, also with both switches on', () async {
      add();
      await settings.set('autoEdits', true);
      await settings.set('autoRunBuilds', true);
      for (final choice in [Approval.once, Approval.always, Approval.declined]) {
        ran.clear();
        call('query_database', {'connection': 'Shop', 'sql': 'DELETE FROM t'});
        final a = agent();
        final done = a.send('go');
        await until(() => a.waiting);
        expect(ran, isEmpty);
        expect(card(a).canAlways, isFalse);
        expect(card(a).listLine, isNull);
        a.answer(card(a), choice);
        await done;
        expect(ran, hasLength(choice == Approval.once ? 1 : 0));
        expect(sent(), contains(choice == Approval.once ? 'Rows affected: 2' : 'declined'));
        if (choice == Approval.once) expect(ran.single.read, isFalse);
      }
    });

    test('a connection that changed while asking is not used', () async {
      add();
      call('query_database', {'connection': 'Shop', 'sql': 'DELETE FROM t'});
      final a = agent();
      final done = a.send('go');
      await until(() => a.waiting);
      dbs.put(shop(local: false), old: dbs.all.single);
      a.answer(card(a), Approval.once);
      await done;
      expect(ran, isEmpty);
      expect(card(a).status, ToolStatus.failed);
    });

    test('SQL that cannot run is refused before asking', () async {
      add();
      call('query_database', {'connection': 'Shop', 'sql': 'DROP TABLE t\nGO'});
      await agent().send('go');
      expect(ran, isEmpty);
      expect(sent(), contains('GO is not SQL'));
    });

    test('Stop cancels, and long results are cut', () async {
      add();
      reply = (r) async {
        await r.cancel;
        throw DbException('Stopped by the user.');
      };
      call('query_database', {'connection': 'Shop', 'sql': 'SELECT 1'});
      final a = agent();
      final done = a.send('go');
      await until(() => ran.isNotEmpty);
      a.stop();
      await done;
      expect(card(a).result, 'Stopped by the user.');

      reply = (_) async => DbResult([
            DbTable(['x'], [for (var i = 0; i < 200; i++) ['y' * 3000]], more: true),
          ]);
      call('query_database', {'connection': 'Shop', 'sql': 'SELECT 1'});
      final b = agent();
      server.replies.removeAt(0);
      await b.send('go');
      expect(card(b).result.length, lessThan(maxDatabaseText + 200));
      expect(card(b).result, contains('Ask for fewer rows'));
    });

    test('the password is nowhere: chat file, requests, errors', () async {
      add();
      reply = (_) async => throw DbException('login $_secret failed');
      final save = File(p.join(tmp.path, 'chat.json'));
      call('query_database', {'connection': 'Shop', 'sql': 'SELECT 1'});
      final a = agent(save);
      await a.send('go');
      expect(card(a).result, 'login ••• failed');
      expect(save.readAsStringSync(), isNot(contains(_secret)));
      expect(jsonEncode(server.requests), isNot(contains(_secret)));
      // A saved chat shows the card again.
      final again = agent(save);
      expect(card(again).kind, ToolKind.database);
    });

    test('the tables are described', () async {
      add();
      reply = (r) async => DbResult([
            DbTable([], [
              ['dbo', 't', 'table', 'id', 'int', '1', null],
              ['dbo', 't', 'table', 'n', 'int', '0', '((0))'],
            ]),
            if (r.sql.length > 1) ...[
              DbTable([], [['fk', 'FOREIGN KEY (n) REFERENCES dbo.u (id)']]),
              DbTable([], []),
            ],
          ]);
      call('describe_database', {'connection': 'Shop'});
      final a = agent();
      await a.send('go');
      expect(card(a).result, 'dbo.t (table): id int NOT NULL, n int default ((0))');
      call('describe_database', {'connection': 'Shop', 'table': "dbo.o'x"});
      await a.send('go');
      expect(ran.last.sql.first, contains("lower(N'o''x')"));
      for (final s in ran.last.sql) {
        expect(ran.last.read, isTrue);
        expect(s, isNot(contains(';')));
      }
      expect(card(a).result, contains('Keys:\n  fk FOREIGN KEY'));
    });
  });

  group('Claude chat', () {
    late Directory built;
    late ClaudeProgram fake;
    final open = <ClaudeChat>[];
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
    tearDown(() {
      for (final c in open) {
        c.close();
      }
      open.clear();
    });

    ClaudeChat chat() {
      final c = ClaudeChat(
          workspace: ws, settings: settings, databases: dbs, find: () => fake);
      open.add(c);
      return c;
    }

    List<Map> log() => [
          for (final l in File(p.join(ws.root, 'fake.log')).readAsLinesSync())
            jsonDecode(l) as Map,
        ];
    List<Map> starts() => [for (final l in log()) if (l['args'] != null) l];
    String db(String name, Map args) =>
        'db ${jsonEncode({'name': name, 'arguments': args})}';
    ToolItem card(ClaudeChat c) => c.items.whereType<ToolItem>().last;
    String said(ClaudeChat c) => c.items.whereType<AssistantItem>().last.text;

    test('the tools come and go with the allowed connections', () async {
      add(shop(claude: false));
      final c = chat();
      await c.send('hello');
      expect(starts().last['args'], isNot(contains('--mcp-config')));
      dbs.put(shop(), old: dbs.all.single);
      await c.send('hello again');
      final args = (starts().last['args'] as List).cast<String>();
      expect(starts(), hasLength(2));
      expect(args, contains('--resume'));
      expect(jsonDecode(args[args.indexOf('--mcp-config') + 1]), {
        'mcpServers': {
          'dats_coding_databases': {'type': 'sdk', 'name': 'dats_coding_databases'},
        },
      });
      expect(args[args.indexOf('--allowedTools') + 1].split(','), hasLength(3));
      expect(args.join(' '), isNot(contains('dangerously')));
    });

    test('a read runs without asking', () async {
      add();
      final c = chat();
      await c.send(db('query_database', {'connection': 'Shop', 'sql': 'SELECT 1'}));
      expect(ran.single.read, isTrue);
      expect(said(c), contains('id | name'));
      expect(c.items.whereType<ToolItem>(), hasLength(1));
      expect(card(c).status, ToolStatus.done);
      expect(card(c).details, contains('Database: sales'));
      final served = jsonEncode(log());
      expect(served, contains('inputSchema'));
      expect(served, contains('-32601'));
      expect(served, isNot(contains(_secret)));
    });

    test('a change asks on the one card', () async {
      File(p.join(ws.root, 'fake.json')).writeAsStringSync('{"meta": "no"}');
      add();
      final c = chat();
      for (final choice in [Approval.once, Approval.always, Approval.declined]) {
        ran.clear();
        final before = c.items.whereType<ToolItem>().length;
        final done = c.send(db('query_database', {'connection': 'Shop', 'sql': 'DROP TABLE t'}));
        await until(() => c.waiting);
        expect(ran, isEmpty);
        expect(c.items.whereType<ToolItem>(), hasLength(before + 1));
        expect(card(c).canAlways, isFalse);
        c.answer(card(c), choice);
        await done;
        expect(ran, hasLength(choice == Approval.once ? 1 : 0));
        expect(card(c).status,
            choice == Approval.once ? ToolStatus.done : ToolStatus.declined);
      }
    });

    test('a connection for local chats only stays hidden', () async {
      add();
      dbs.put(const DbConnection(name: 'Private', dialect: SqlDialect.postgres,
          server: 'x', port: 1, database: 'x', user: 'x'), password: _secret);
      final c = chat();
      await c.send(db('list_databases', {}));
      expect(said(c), 'Got: Shop (SQL Server)');
      await c.send(db('query_database', {'connection': 'Private', 'sql': 'SELECT 1'}));
      expect(ran, isEmpty);
      expect(said(c), allOf(contains('"Private" cannot be used now'), contains('Shop'), isNot(contains('PostgreSQL'))));
    });

    test('Claude hears of a new choice once, and goes on without a restart', () async {
      add();
      add(stock());
      add(DbConnection(name: 'Mine', dialect: SqlDialect.postgres,
          server: 'x', port: 1, database: 'x', user: 'x'));
      dbs.chooseOne(dbs.all.first);
      final c = chat();
      List<String> notes() => [
            for (final l in File(p.join(ws.root, 'fake.log')).readAsLinesSync())
              if (l.contains('Note from the app')) l,
          ];
      await c.send(db('query_database', {'sql': 'SELECT 1'}));
      expect(used.last, 'Shop');
      await c.send('hello');
      expect(notes(), hasLength(1));
      expect(notes().last, allOf(contains('Shop'), isNot(contains('db1'))));
      dbs.chooseOne(dbs.all[1]);
      await c.send(db('query_database', {'sql': 'SELECT 1'}));
      expect(used.last, 'Stock');
      expect(notes(), hasLength(2));
      expect(notes().last, allOf(contains('Stock'), isNot(contains('secret-'))));
      await c.send(db('query_database', {'connection': 'Shop', 'sql': 'SELECT 1'}));
      expect(said(c), contains('"Shop" cannot be used now'));
      ran.clear();
      dbs.chooseOne(dbs.all[2]);
      await c.send(db('query_database', {'sql': 'SELECT 1'}));
      expect(said(c), contains('not allowed for Claude chats'));
      expect(notes().last, isNot(contains('Mine')));
      dbs.choose(Databases.none);
      await c.send(db('list_databases', {}));
      expect(said(c), contains('No database is chosen'));
      expect(ran, isEmpty);
      expect(starts(), hasLength(1));
      for (final i in c.items.whereType<UserItem>()) {
        expect(i.text, isNot(contains('Note from')));
      }
    });

    test('Stop cancels a query and a question', () async {
      add();
      final c = chat();
      reply = (r) async {
        await r.cancel;
        throw DbException('Stopped by the user.');
      };
      var done = c.send(db('query_database', {'connection': 'Shop', 'sql': 'SELECT 1'}));
      await until(() => ran.isNotEmpty);
      c.stop();
      await done;
      expect(card(c).result, contains('Stopped by the user.'));
      ran.clear();
      done = c.send(db('query_database', {'connection': 'Shop', 'sql': 'DELETE FROM t'}));
      await until(() => c.waiting);
      c.stop();
      await done;
      expect(ran, isEmpty);
      expect(card(c).status, ToolStatus.declined);
    });
  });

  group('on screen', () {
    Future<void> show(WidgetTester t, Widget w) async {
      t.view.physicalSize = const Size(1000, 1100);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(home: Scaffold(body: w)));
    }

    testWidgets('the card shows all of the SQL and only two buttons', (t) async {
      final a = Agent(
          workspace: ws, settings: settings, client: () => throw '', model: () => null);
      final sql = [for (var i = 0; i < 40; i++) 'DELETE FROM t$i'].join('\n');
      final item = ToolItem('query_database', {'connection': 'Shop', 'sql': sql})
        ..canAlways = false
        ..details = 'Connection: Shop\nServer: db1\nDatabase: sales\n\n$sql\n${showHidden('a\u202eb')}'
        ..approval = Completer()
        ..status = ToolStatus.waiting;
      await show(t, ListView(children: [ToolCard(item, a)]));
      expect(find.textContaining('DELETE FROM t39\na⟨U+202E⟩b'), findsOne);
      expect(find.textContaining('scroll to read all'), findsOne);
      expect(find.bySubtype<ButtonStyleButton>(), findsNWidgets(2));
      await t.tap(find.text('Run'));
      expect(await item.approval!.future, Approval.once);
    });

    Finder box(String label) => find.widgetWithText(TextField, label);
    testWidgets('a connection is added, tested, edited, and removed', (t) async {
      await show(t, DatabasesDialog(dbs));
      await t.tap(find.text('Add'));
      await t.pumpAndSettle();
      expect(find.text('5432'), findsOne);
      await t.tap(find.text('PostgreSQL'));
      await t.pumpAndSettle();
      await t.tap(find.text('Microsoft SQL Server').last);
      await t.pumpAndSettle();
      expect(find.text('1433'), findsOne);
      expect(find.text('User name and password'), findsOne);
      expect(find.text('Claude chats send what they read to Anthropic.'), findsOne);
      await t.tap(find.text('Save'));
      await t.pump();
      expect(find.text('"Name" is empty.'), findsOne);

      await t.enterText(box('Name'), 'Shop');
      await t.enterText(box('Server'), r'db1\two');
      await t.pump();
      expect(find.text('1433'), findsNothing);
      await t.enterText(box('Server'), 'db1,1500');
      await t.enterText(box('Database'), 'sales');
      await t.enterText(box('User'), 'app');
      await t.enterText(box('Password'), _secret);
      reply = (_) async => DbResult([DbTable([''], [['Microsoft SQL Server 2022 (RTM) - 16']])]);
      await t.tap(find.text('Test'));
      await t.pumpAndSettle();
      expect(find.text('It works. Microsoft SQL Server 2022'), findsOne);
      reply = (_) async => throw DbException(DbProblem.certificate);
      await t.tap(find.text('Test'));
      await t.pumpAndSettle();
      expect(find.textContaining('does not trust the certificate'), findsOne);
      // Nothing is switched over for the user.
      await t.tap(find.text('Save'));
      await t.pumpAndSettle();
      var c = dbs.all.single;
      expect((c.server, c.port, c.encrypt, c.trustCertificate, c.local, c.claude),
          ('db1', 1500, true, false, true, false));
      expect(find.text('For local chats'), findsOne);

      await t.tap(find.byTooltip('Edit Shop'));
      await t.pumpAndSettle();
      expect(find.textContaining(_secret), findsNothing);
      expect(find.text('Saved. Empty keeps it'), findsOne);
      await t.tap(find.text('Encrypt the connection'));
      await t.pump();
      expect(find.textContaining('Others on the network'), findsOne);
      await t.tap(find.text('Claude chats may use this'));
      await t.tap(find.text('Save'));
      await t.pumpAndSettle();
      c = dbs.all.single;
      expect((c.encrypt, c.claude), (false, true));
      expect(dbs.hasPassword(c), isTrue);
      expect(find.text('For local and Claude chats'), findsOne);

      await t.tap(find.byTooltip('Remove Shop'));
      await t.pumpAndSettle();
      await t.tap(find.text('Remove'));
      await t.pumpAndSettle();
      expect(dbs.all, isEmpty);
    });

    Future<AppState> app(String folder) async {
      final s = AppState(settings,
          dataDir: Directory(p.join(tmp.path, 'data', 'chats')),
          findClaude: () => null);
      await s.openFolder(folder);
      return s;
    }

    Future<void> open(WidgetTester t, AppState s, double width) async {
      t.view.physicalSize = Size(width, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(DatsCodingApp(s));
      await t.pumpAndSettle();
    }

    Finder picker(String text) => find.descendant(
        of: find.byType(DatabasePicker), matching: find.text(text));
    Future<void> pick(WidgetTester t, String what) async {
      await t.tap(find.byKey(const ValueKey('database')));
      await t.pumpAndSettle();
      await t.tap(find.text(what).last);
      await t.pumpAndSettle();
    }

    test('the choice stays with its folder, through renaming and removing', () async {
      add();
      add(stock());
      final other = p.join(tmp.path, 'other');
      Directory(other).createSync();
      var s = await app(ws.root);
      expect(s.databases!.inUse, hasLength(2));
      s.databases!.chooseOne(s.databases!.all.last);
      await s.openFolder(other);
      expect(s.databases!.inUse, hasLength(2));
      s.databases!.choose(Databases.none);
      await s.openFolder(ws.root);
      expect(s.databases!.chosen!.name, 'Stock');

      s = await app(ws.root);
      final d = s.databases!;
      expect(d.chosen!.name, 'Stock');
      d.put(DbConnection(name: 'Renamed', dialect: SqlDialect.postgres,
          server: 'x', port: 1, database: 'x', user: 'x'), old: d.chosen);
      expect(d.chosen!.name, 'Renamed');
      s = await app(ws.root);
      expect(s.databases!.chosen!.name, 'Renamed');
      s.databases!.remove(s.databases!.chosen!);
      expect(s.databases!.inUse, isEmpty);
      expect(s.databases!.all, hasLength(1));
      s = await app(ws.root);
      expect(s.databases!.inUse, isEmpty);
    });

    testWidgets('one choice for all tabs, also narrow and dark', (t) async {
      late AppState s;
      await t.runAsync(() async => s = await app(ws.root));
      await open(t, s, 1300);
      expect(picker('Add database'), findsOne);
      final d = s.databases!;
      d.put(shop(claude: false), password: _secret);
      await t.pumpAndSettle();
      expect(picker('Shop'), findsOne);
      d.put(stock(), password: _secret);
      await t.pumpAndSettle();
      expect(picker('Shop'), findsOne);
      await pick(t, 'All');
      expect(d.inUse, hasLength(2));
      expect(picker('All'), findsOne);
      await pick(t, 'Shop (SQL Server)');
      expect(find.textContaining('Not allowed'), findsNothing);
      s.newChat('claude');
      await t.pumpAndSettle();
      expect(picker('Shop'), findsOne);
      expect(find.text('Not allowed for Claude chats'), findsOne);
      expect(d.chosen!.claude, isFalse);
      await t.tap(picker('Change'));
      await t.pumpAndSettle();
      expect(find.text('Edit Shop'), findsOne);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      await settings.set('dark', false);
      for (final width in [1300.0, 1000.0, 800.0, 700.0]) {
        t.view.physicalSize = Size(width, 900);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull, reason: '$width');
      }
      final long = DbConnection(name: 'A very long name for a database connection',
          dialect: SqlDialect.sqlServer, server: 'x', port: 1, database: 'x', user: 'x');
      d.put(long, old: d.chosen);
      for (final width in [500.0, 300.0, 220.0]) {
        await t.pumpWidget(MaterialApp(home: Scaffold(body: Center(
            child: SizedBox(width: width, child: ChatPane(s, s.chat!))))));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull, reason: '$width');
      }
      await t.pumpWidget(DatsCodingApp(s));
      await t.pumpAndSettle();
      await pick(t, 'None');
      expect(find.textContaining('Not allowed'), findsNothing);
      s.selectChat(s.chats.first);
      await t.pumpAndSettle();
      expect(picker('None'), findsOne);
      await pick(t, 'Manage databases…');
      expect(find.byType(DatabasesDialog), findsOne);
    });
  });
}
