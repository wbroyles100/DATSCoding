import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:dats_coding/app_state.dart' hide Link;
import 'package:dats_coding/core/build_commands.dart';
import 'package:dats_coding/core/chat.dart';
import 'package:dats_coding/core/settings.dart';
import 'package:dats_coding/core/workspace.dart';
import 'package:dats_coding/main.dart';
import 'package:dats_coding/ui/chat.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Directory tmp;
  late Workspace ws;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('dats');
    Directory(p.join(tmp.path, 'proj', 'test')).createSync(recursive: true);
    ws = Workspace(p.join(tmp.path, 'proj'));
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  bool ok(String c, {List<String>? list, bool bash = false}) =>
      isBuildCommand(c, list ?? defaultBuildCommands, ws, bash: bash);

  test('listed commands run, in either shell', () {
    for (final c in [
      ...defaultBuildCommands,
      '  flutter build windows --release ',
      'Flutter   TEST test/a_test.dart',
      'flutter test --name "adds two numbers"',
      'flutter test --plain-name=\'it works\'',
      'flutter build windows --dart-define=A=b,c',
      'dart format .',
      'dotnet build App.sln -c Release -p:Version=1.2.3 -v:m -m:4',
      'dotnet build "My App/App.csproj" --output=bin/out',
      'msbuild App.sln /t:Build /p:Configuration=Release;'.replaceAll(';', ''),
      'msbuild /m /nologo /v:minimal',
    ]) {
      expect(ok(c), isTrue, reason: c);
      expect(ok(c, bash: true), isTrue, reason: 'bash: $c');
    }
    expect(ok(r'flutter test test\a_test.dart'), isTrue);
    expect(ok('dotnet build "${p.join(ws.root, 'App.sln')}"'), isTrue);
    expect(ok('dotnet build -p:OutDir=${p.join(ws.root, 'out')}'), isTrue);
  });

  test('everything else asks, in either shell', () {
    final outside = p.join(tmp.path, 'x');
    for (final c in [
      '', ' ', 'flutter', 'dir', 'git push', 'git checkout x',
      'git status --porcelain=v9 | x', 'git diff --output=x',
      'git diff --output x', 'git diff --ext-diff', 'git diff --textconv',
      'git log --output=x', 'git log -p --ext-diff', 'git -c a=b status',
      'git diff --no-index a ../b', 'adb install x.apk', 'adb shell',
      'curl x', 'dotnet ef database update',
      'flutter pub add x', 'dart pub publish',
      // Not on the list, or only similar.
      'flutter run', 'dotnet run', 'dotnet watch', 'dotnet publish',
      'dart pub publish', 'dotnet nuget push a.nupkg', 'flutter builder',
      'flutters build', 'flutter  pub  add http', 'flutter --verbose build',
      'flutter.bat build', r'.\flutter build', './flutter build',
      r'C:\x\dotnet.exe build', 'A=1 flutter build', '"flutter" build',
      '& flutter build', "'flutter' build",
      // Combined with something else.
      'flutter build; del x', 'flutter build && del x', 'flutter build & del x',
      'flutter build || del x', 'flutter build | more', 'flutter build\ndel x',
      'flutter build\r\ndel x', 'flutter build\u2028del x', 'flutter\tbuild',
      'flutter build > x', 'flutter build 2>&1', 'flutter build < x',
      'flutter test "a;b"',
      // Things a shell would fill in.
      r'flutter build $(del x)', 'flutter build `del x`', r'flutter build $x',
      r'flutter build "$x"', 'flutter build %TEMP%', 'flutter build ^x',
      'flutter build {x}', 'dotnet build @args.rsp', 'flutter build (x)',
      'dart format *', 'dart format .?', 'dart format [.][.]',
      // Quotes that do not add up, or can be read in two ways.
      'flutter test "a', "flutter test 'a", 'flutter test a"b"',
      'flutter test "a"b', 'flutter test "a""b"', 'flutter test "."\'.\'',
      'flutter test \'a" "b\'', r'flutter test "a\" b',
      'flutter test \u201ca\u201d',
      // Outside the folder.
      'dart format ..', 'dart format ../x', r'dart format ..\x',
      'dart format "a/../../x"', 'dart format ~', 'dart format ~/x',
      'dart format /', 'dart format /etc', r'dart format \x',
      r'dart format \\server\share', 'dart format //server/share',
      'dart format C:', 'dart format C:x', r'dart format C:\x', 'dart format C:/x',
      'dart format $outside', 'dotnet build --output=$outside',
      'dotnet build -o:$outside', 'dotnet build -p:OutDir=$outside',
      'dotnet build /p:OutDir=$outside', 'dotnet build -p:A=b,OutDir=C:/x',
      'dotnet build -p:OutDir="$outside"', 'dotnet build -p:OutDir=/x',
      'dotnet build /c', 'dotnet build /logger:x.dll', 'flutter build /p:A=b',
      'dotnet restore --source https://x.test',
      'dotnet restore --source=//server/share',
    ]) {
      expect(ok(c), isFalse, reason: c);
      expect(ok(c, bash: true), isFalse, reason: 'bash: $c');
    }
    // A backslash hides characters from bash.
    expect(ok(r'dart format .\./x', bash: true), isFalse);
    expect(ok(r'dart format \/x', bash: true), isFalse);
  });

  test('a link in the folder does not lead outside', () async {
    final link = p.join(ws.root, 'link');
    if (Platform.isWindows) {
      await Process.run('cmd', ['/c', 'mklink', '/J', link, tmp.path]);
    } else {
      Link(link).createSync(tmp.path);
    }
    expect(ok('dart format link/x'), isFalse);
  });

  test('the list can be edited or empty', () {
    expect(ok('flutter build', list: []), isFalse);
    expect(ok('flutter build', list: ['', '  ']), isFalse);
    expect(ok('npm run build', list: ['npm  run build']), isTrue);
    expect(ok('npm run builds', list: ['npm run build']), isFalse);
    // A bad line in the settings file allows nothing.
    expect(ok('powershell -File x.ps1', list: ['powershell']), isFalse);
    for (final good in ['', 'dotnet run', 'python -m pytest', 'cargo build']) {
      expect(checkBuildLine(good), isNull, reason: good);
    }
    for (final bad in [
      'powershell', 'PWSH.exe', 'cmd /c', 'bash -c', 'sh', 'python', 'node',
      'wsl', 'powershell -Command', 'a; b', 'a && b', 'a > b', r'.\build.cmd',
      r'C:\x.exe', '"a b" c', r'a $x',
    ]) {
      expect(checkBuildLine(bad), isNotNull, reason: bad);
    }
  });

  test('a command can be put on the list, no wider than needed', () {
    String? line(String c, [List<String> list = defaultBuildCommands]) =>
        buildLineFor(c, list, ws, bash: false);
    expect(line(' npm run build '), 'npm run build');
    expect(ok('npm run build --prod', list: ['npm run build']), isTrue);
    for (final c in [
      'npm run a && npm run b', 'dir > x.txt', 'dart format ../x', 'python',
      'powershell', r'.\build.cmd', r'echo "$x"', 'dir C:/', 'echo \u201ca\u201d',
    ]) {
      final exact = line(c)!;
      expect(exact, '= $c');
      expect(checkBuildLine(exact), isNull, reason: c);
      expect(ok(c, list: [exact]), isTrue, reason: c);
      expect(ok(c, list: [exact], bash: true), isTrue, reason: c);
      expect(line(c, [exact]), isNull);
      for (final other in ['$c x', 'x $c', '$c; x', '$c\nx', c.toUpperCase()]) {
        if (other != c) {
          expect(ok(other, list: [exact]), isFalse, reason: other);
        }
      }
    }
    // An exact line does not work as a plain one.
    expect(ok('npm test --x', list: ['= npm test']), isFalse);
    // Covered already, or not possible.
    for (final c in ['flutter build', 'flutter test x', 'a\nb', 'a\r\nb', '',
      'a\u200bb', 'x' * 1001]) {
      expect(line(c), isNull, reason: c);
    }
    expect(checkBuildLine('='), isNotNull);
    expect(checkBuildLine('= '), isNotNull);
  });

  test('no text in the app was garbled by a wrong encoding', () {
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is! File) continue;
      expect(f.readAsStringSync(), isNot(contains(RegExp('\u00e2\u20ac|\u00c3|\u00c2'))),
          reason: f.path);
    }
  });

  testWidgets('the button on the card adds the command', (t) async {
    SharedPreferences.setMockInitialValues({});
    final state = AppState(Settings(await SharedPreferences.getInstance()));
    await t.runAsync(() => state.openFolder(ws.root));
    final item = ToolItem('run_command', {'command': 'a && b'})
      ..status = ToolStatus.waiting
      ..approval = Completer()
      ..listLine = '= a && b';
    state.chat!.items.add(item);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    Future<void> show(double width) async {
      t.view.physicalSize = Size(width, 900);
      await t.pumpWidget(MaterialApp(
          home: Scaffold(
              body: ChatPane(state, state.chat!, key: UniqueKey()))));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    }

    await show(1000);
    await show(320);
    expect(find.text('Adds: = a && b (only this exact command)'), findsOneWidget);
    expect(find.text('Run'), findsOneWidget);
    expect(find.text('Decline'), findsOneWidget);
    expect(find.text('Run, and allow this command in this chat'), findsOneWidget);
    await t.tap(find.text('Run, and add to command list'));
    expect(await item.approval!.future, Approval.listed);
    item
      ..status = ToolStatus.done
      ..note = 'Added to the command list.';
    await show(320);
    expect(find.text('Added to the command list.'), findsOneWidget);
    item
      ..status = ToolStatus.waiting
      ..note = ''
      ..listLine = null;
    await show(320);
    expect(find.text('Run, and add to command list'), findsNothing);
    expect(find.text('Run'), findsOneWidget);
  });

  testWidgets('the switch, the list, and its reset', (t) async {
    SharedPreferences.setMockInitialValues({});
    final settings = Settings(await SharedPreferences.getInstance());
    final state = AppState(settings, findClaude: () => null);
    await t.runAsync(() => state.openFolder(ws.root));
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    // The chat pane is never narrower than 320.
    for (final width in [1400.0, 900.0, 500.0, 320.0]) {
      t.view.physicalSize = Size(width, 900);
      await t.pumpWidget(MaterialApp(
          home: Scaffold(body: ChatPane(state, state.chat!))));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull, reason: '$width');
      expect(find.text('Run build commands without asking').hitTestable(),
          findsOneWidget);
      expect(find.text('Apply edits without asking').hitTestable(),
          findsOneWidget);
    }
    t.view.physicalSize = const Size(1400, 900);
    await t.pumpWidget(DatsCodingApp(state));
    await t.pumpAndSettle();
    expect(settings.autoRunBuilds, isFalse);
    await t.tap(find.byKey(const ValueKey('autoBuilds')));
    await t.pumpAndSettle();
    expect(settings.autoRunBuilds, isTrue);
    expect(settings.autoApproveEdits, isFalse);

    Future<void> open() async {
      await t.tap(find.byIcon(Icons.settings_outlined));
      await t.pumpAndSettle();
    }

    final box = find.byWidgetPredicate((w) =>
        w is TextField &&
        (w.decoration?.labelText ?? '').startsWith('Build commands'));
    Future<void> save() async {
      await t.tap(find.text('Save').last);
      await t.pump(const Duration(milliseconds: 50));
      await t.pumpAndSettle();
    }

    await open();
    await t.enterText(box, 'npm run build\n\n  cmd ');
    await save();
    expect(find.textContaining('would allow any command'), findsOneWidget);
    expect(settings.buildCommands, defaultBuildCommands);
    await t.enterText(box, 'npm run build\n\n');
    await save();
    expect(settings.buildCommands, ['npm run build']);
    await open();
    await t.ensureVisible(find.text('Reset to defaults'));
    await t.tap(find.text('Reset to defaults'));
    await t.pumpAndSettle();
    await save();
    expect(settings.buildCommands, defaultBuildCommands);
  });
}
