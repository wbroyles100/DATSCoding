import 'dart:convert';
import 'dart:io';

import 'package:dats_coding/app_state.dart';
import 'package:dats_coding/core/build_commands.dart';
import 'package:dats_coding/core/agent.dart';
import 'package:dats_coding/core/claude_chat.dart';
import 'package:dats_coding/core/claude_program.dart';
import 'package:dats_coding/core/db/database.dart';
import 'package:dats_coding/core/db/dpapi.dart' as dpapi;
import 'package:dats_coding/core/db/sql_check.dart';
import 'package:dats_coding/core/old_data.dart';
import 'package:dats_coding/core/settings.dart';
import 'package:dats_coding/core/settings_file.dart';
import 'package:dats_coding/ui/home.dart';
import 'package:dats_coding/ui/start.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

const _secret = 'hunter2-secret';

void main() {
  late Directory tmp;
  late String project;
  var oldAppOpen = false;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('dats');
    project = p.join(tmp.path, 'proj');
    Directory(project).createSync();
    oldAppOpen = false;
  });
  tearDown(() async {
    for (var i = 0; ; i++) {
      try {
        return tmp.deleteSync(recursive: true);
      } on FileSystemException {
        if (i == 50) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  });

  OldData data({void Function(String)? copied}) =>
      OldData(tmp, running: () async => oldAppOpen, copied: copied);
  File at(String path) => File(p.join(tmp.path, path));
  void write(String path, String text) => at(path)
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(text);

  Map<String, String> bytes(Directory d) => {
        if (d.existsSync())
          for (final f in d.listSync(recursive: true).whereType<File>())
            p.relative(f.path, from: d.path):
                '${f.lastModifiedSync()} ${base64.encode(f.readAsBytesSync())}',
      };
  Map<String, String> before() => {
        ...bytes(Directory(p.join(tmp.path, 'LmStudioCode'))),
        ...bytes(Directory(p.join(tmp.path, 'dev.local'))),
      };

  /// What someone who has used everything has, as the old app wrote it.
  Future<void> oldData() async {
    SharedPreferences.setMockInitialValues({});
    final s = AppState(Settings(await SharedPreferences.getInstance()),
        dataDir: Directory(p.join(tmp.path, 'LmStudioCode', 'chats')),
        findClaude: () => null);
    await s.openFolder(project);
    s.databases!.put(
        const DbConnection(name: 'Shop', dialect: SqlDialect.sqlServer,
            server: 'db1', port: 1433, database: 'sales', user: 'app'),
        password: _secret);
    s.databases!.chooseOne(s.databases!.all.single);
    s.memory!.write('# Memory\n\n- one\n');
    s.memory!.write('# Memory\n\n- one\n- two\n');
    (s.chat! as Agent).history.add({'role': 'user', 'content': 'grüße'});
    s.newChat('local');
    s.newChat('claude');
    final chats = p.join(tmp.path, 'LmStudioCode', 'chats');
    final tabs = Directory(chats).listSync().whereType<File>()
        .singleWhere((f) => f.path.endsWith('.tabs'));
    final list = (jsonDecode(tabs.readAsStringSync()) as Map)['tabs'] as List;
    write(p.join(chats, '${list.first['file']}'), jsonEncode({
      'folder': project,
      'messages': [
        {'role': 'user', 'content': 'grüße'},
        {'role': 'assistant', 'content': 'hello'},
      ],
    }));
    write(p.join(chats, '${list.last['file']}'), jsonEncode({
      'kind': 'claude',
      'folder': project,
      'session': '11111111-2222-3333-4444-555555555555',
      'items': [
        {'type': 'user', 'text': 'save to ${p.join(tmp.path, 'LmStudioCode', 'memory.md')}'},
      ],
    }));
    write('LmStudioCode/chats/half.json.tmp', 'half');
    write('dev.local/lmstudio_code/shared_preferences.json', jsonEncode({
      'flutter.recent': [project, r'C:\other'],
      'flutter.dark': false,
      'flutter.autoEdits': true,
      'flutter.autoBuilds': true,
      'flutter.buildCommands': ['flutter test', 'my build'],
      'flutter.editorShare': 0.55,
      'flutter.treeWidth': 300.0,
      'flutter.context': 8192,
      'flutter.url': 'http://127.0.0.1:9',
      'flutter.claudeFolders': [project],
    }));
  }

  /// The app as it starts with the new folder.
  Future<AppState> start() async {
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance =
        SettingsFile.open(at('DATS Coding/settings.json'));
    return AppState(Settings(await SharedPreferences.getInstance()),
        dataDir: Directory(p.join(tmp.path, 'DATS Coding', 'chats')),
        findClaude: () => null);
  }

  test('everything comes over, and the old files stay as they were', () async {
    await oldData();
    final was = before();
    expect(await data().bringOver(), isTrue);
    final s = await start();
    expect(s.settings.recent, [project, r'C:\other']);
    expect((s.settings.dark, s.settings.autoApproveEdits, s.settings.autoRunBuilds),
        (false, true, true));
    expect(s.settings.buildCommands,
        ['flutter test', 'my build', ...buildCommandsSince2]);
    expect((s.settings.editorShare, s.settings.treeWidth, s.settings.contextLength),
        (0.55, 300.0, 8192));
    expect(s.settings.claudeFolders, [project]);
    await s.openFolder(project);
    expect([for (final c in s.chats) c.kind], ['local', 'local', 'claude']);
    expect(s.chat, s.chats.last);
    expect(s.chats.first.title, 'grüße');
    expect(s.chats.first.items, hasLength(2));
    expect(s.memory!.text, '# Memory\n\n- one\n- two\n');
    expect(s.memory!.backup.readAsStringSync(), '# Memory\n\n- one\n');
    expect(s.databases!.chosen!.name, 'Shop');
    expect(dpapi.unprotect(
        (jsonDecode(at('DATS Coding/databases.json').readAsStringSync())
            as Map)['connections'][0]['password'] as String), _secret);

    // Working on does not touch them either.
    await s.settings.set('dark', true);
    s.memory!.write('# Memory\n\n- three\n');
    s.newChat('local');
    s.databases!.remove(s.databases!.all.single);
    expect(before(), was);
    expect(tmp.listSync().map((e) => p.basename(e.path)),
        unorderedEquals(['proj', 'LmStudioCode', 'dev.local', 'DATS Coding']));
    expect(bytes(data().home).keys, isNot(contains(contains('half'))));

    // The second start leaves the new data alone, also with the old app open.
    final now = bytes(data().home);
    oldAppOpen = true;
    expect(await data().bringOver(), isFalse);
    expect(bytes(data().home), now);
    expect((await start()).settings.dark, isTrue);
  });

  test('nothing to bring over, or new data already there', () async {
    expect(await data().bringOver(), isFalse);
    expect(data().home.existsSync(), isFalse);
    await oldData();
    write('DATS Coding/memory.md', 'new');
    final was = before();
    expect(await data().bringOver(), isFalse);
    expect(bytes(data().home).keys, ['memory.md']);
    expect(before(), was);
  });

  test('empty new folders do not count as data', () async {
    await oldData();
    Directory(p.join(tmp.path, 'DATS Coding', 'chats')).createSync(recursive: true);
    expect(await data().bringOver(), isTrue);
    expect(at('DATS Coding/memory.md').existsSync(), isTrue);
  });

  test('damaged and missing files', () async {
    write('LmStudioCode/chats/x.json', '{"messages": [');
    write('LmStudioCode/databases.json', '{"conn');
    write('dev.local/lmstudio_code/shared_preferences.json', '{"flutter.dark');
    final was = before();
    expect(await data().bringOver(), isTrue);
    // As they were, so that nothing in them is lost.
    expect(at('DATS Coding/chats/x.json').readAsStringSync(), '{"messages": [');
    final file = SettingsFile.open(at('DATS Coding/settings.json'));
    expect(file.problem, contains('could not be read'));
    final s = await start();
    expect(s.databases!.problem, contains('cannot be read'));
    await s.settings.set('dark', false);
    expect(at('DATS Coding/settings.json.damaged').readAsStringSync(), '{"flutter.dark');
    expect((await start()).settings.dark, isFalse);
    expect(before(), was);
  });

  test('only settings, or only chats', () async {
    write('dev.local/lmstudio_code/shared_preferences.json', '{"flutter.dark":false}');
    expect(await data().bringOver(), isTrue);
    expect((await start()).settings.dark, isFalse);
    data().home.deleteSync(recursive: true);
    Directory(p.join(tmp.path, 'dev.local')).deleteSync(recursive: true);
    write('LmStudioCode/chats/x.json', '{}');
    expect(await data().bringOver(), isTrue);
    expect(bytes(data().home).keys, [p.join('chats', 'x.json')]);
  });

  final problem = throwsA(isA<OldDataProblem>());

  test('an interrupted copy starts again', () async {
    await oldData();
    final was = before();
    var n = 0;
    await expectLater(
        data(copied: (_) => ++n == 3 ? throw const FileSystemException('disk full') : null)
            .bringOver(),
        problem);
    expect(data().home.existsSync(), isFalse);
    // Also when something wrong was left there.
    write('DATS Coding.part/chats/wrong.json', 'x');
    expect(await data().bringOver(), isTrue);
    expect(bytes(data().home).keys, isNot(contains(contains('wrong'))));
    expect(bytes(data().home).length, bytes(data().old).length); // - .tmp + settings
    expect(before(), was);
  });

  test('a file that cannot be read stops it', () async {
    await oldData();
    final f = await at('LmStudioCode/memory.md').open(mode: FileMode.append);
    await f.lock();
    await expectLater(data().bringOver(), problem);
    expect(data().home.existsSync(), isFalse);
    await f.unlock();
    await f.close();
    expect(await data().bringOver(), isTrue);
  }, skip: !Platform.isWindows);

  test('changes while it copies, and an old app that is opened then', () async {
    await oldData();
    await expectLater(
        data(copied: (n) => n == 'memory.md' ? write('LmStudioCode/memory.md', 'later') : null)
            .bringOver(),
        problem);
    expect(data().home.existsSync(), isFalse);
    await expectLater(data(copied: (_) => oldAppOpen = true).bringOver(), problem);
    expect(data().home.existsSync(), isFalse);
    oldAppOpen = false;
    expect(await data().bringOver(), isTrue);
    expect(at('DATS Coding/memory.md').readAsStringSync(), 'later');
  });

  test('two windows at once', () async {
    await oldData();
    final r = await Future.wait([
      for (var i = 0; i < 2; i++)
        data().bringOver().then<Object>((v) => v, onError: (Object e) => e),
    ]);
    expect(r.where((v) => v == true), hasLength(1));
    expect(r.where((v) => v == false || v is OldDataProblem), hasLength(1));
  });

  test('the old app is found by its name, for this user only', () async {
    String row(String name, int id, int session) =>
        '"$name","$id","Console","$session","10,000 K"\r\n';
    final self = row('dats_coding.exe', 5, 2);
    expect(oldAppIn('$self${row('LmStudio_Code.exe', 6, 2)}', 5), isTrue);
    expect(oldAppIn('$self${row('lmstudio_code.exe', 6, 1)}', 5), isFalse);
    expect(oldAppIn('$self${row('LM Studio.exe', 6, 2)}', 5), isFalse);
    expect(() => oldAppIn('ERROR', 5), problem);
    if (Platform.isWindows) await oldAppRunning(); // Does not throw.
  });

  test('a Claude chat goes on, and gets the new place of the memory', () async {
    await oldData();
    expect(await data().bringOver(), isTrue);
    final dart = p.join(Platform.environment['FLUTTER_ROOT']!, 'bin', 'cache',
        'dart-sdk', 'bin', Platform.isWindows ? 'dart.exe' : 'dart');
    final out = p.join(tmp.path, 'fake.dill');
    final r = Process.runSync(
        dart, ['compile', 'kernel', 'test/fake_claude.dart', '-o', out]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    final settings = (await start()).settings;
    final s = AppState(settings,
        dataDir: Directory(p.join(tmp.path, 'DATS Coding', 'chats')),
        findClaude: () => ClaudeProgram(dart, [out]));
    await s.openFolder(project);
    final c = s.chat! as ClaudeChat;
    expect(c.sessionId, '11111111-2222-3333-4444-555555555555');
    await c.send('hello');
    c.close();
    final args = [
      for (final l in at('proj/fake.log').readAsLinesSync())
        if ((jsonDecode(l) as Map)['args'] case final List a) a.cast<String>(),
    ].last;
    expect(args[args.indexOf('--resume') + 1], '11111111-2222-3333-4444-555555555555');
    final prompt = args[args.indexOf('--append-system-prompt') + 1];
    expect(prompt, contains(p.join('DATS Coding', 'memory.md')));
    expect(prompt, isNot(contains('LmStudioCode')));
    expect(prompt, contains('out of date'));
  });

  testWidgets('says why there is no data yet, and what was copied', (t) async {
    await t.runAsync(() async {
      await oldData();
      SharedPreferences.resetStatic();
      oldAppOpen = true;
      Future<void> until(Finder f) async {
        for (var i = 0; f.evaluate().isEmpty; i++) {
          if (i > 200) fail('Not there: $f');
          await Future<void>.delayed(const Duration(milliseconds: 25));
          await t.pump();
        }
      }

      await t.pumpWidget(Start(data()));
      await until(find.textContaining('is still open'));
      expect(find.byType(Home), findsNothing);
      expect(data().home.existsSync(), isFalse);
      oldAppOpen = false;
      await t.tap(find.text('Try again'));
      await until(find.textContaining('were copied from'));
      expect(find.byType(Home), findsOne);
      await t.tap(find.text('OK'));
      await until(find.text(r'C:\other'));
    });
  });

  testWidgets('a start that fails in any other way says so too', (t) async {
    await t.runAsync(() async {
      write('LmStudioCode/memory.md', 'x');
      SharedPreferences.resetStatic();
      var broken = true;
      await t.pumpWidget(Start(OldData(tmp,
          running: () async => broken ? throw StateError('odd') : false)));
      expect(find.textContaining('Getting your data ready'), findsOne);
      Future<void> until(Finder f) async {
        for (var i = 0; f.evaluate().isEmpty; i++) {
          if (i > 200) fail('Not there: $f');
          await Future<void>.delayed(const Duration(milliseconds: 25));
          await t.pump();
        }
      }

      await until(find.text('Try again'));
      expect(find.textContaining('could not start'), findsOne);
      expect(find.textContaining('odd'), findsOne);
      expect(find.text('Close'), findsOne);
      expect(find.byType(Home), findsNothing);
      broken = false;
      await t.tap(find.text('Try again'));
      await until(find.byType(Home));
    });
  });
}
