import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dats_coding/app_state.dart' hide Link;
import 'package:dats_coding/core/activity.dart';
import 'package:dats_coding/core/agent.dart' show Agent;
import 'package:dats_coding/core/background.dart';
import 'package:dats_coding/core/chat.dart';
import 'package:dats_coding/core/claude_chat.dart';
import 'package:dats_coding/core/explorer.dart';
import 'package:dats_coding/core/images.dart';
import 'package:dats_coding/core/settings.dart';
import 'package:dats_coding/main.dart';
import 'package:dats_coding/ui/about_dialog.dart';
import 'package:dats_coding/ui/activity_line.dart';
import 'package:dats_coding/ui/image_view.dart';
import 'package:dats_coding/ui/markdown.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'background_test.dart' show dartExe;
import 'pictures.dart';

/// Set to a folder to keep pictures of the window there, to look at.
final _shots = Platform.environment['DATS_SHOTS'];

void main() {
  late Directory tmp;
  late AppState state;
  late Settings settings;
  File disk(String name) => File(p.join(tmp.path, 'app', name));

  setUpAll(() async {
    if (_shots == null) return;
    final root = Platform.environment['FLUTTER_ROOT']!;
    Future<void> font(String family, String path) =>
        (FontLoader(family)
              ..addFont(Future.value(
                  ByteData.sublistView(File(path).readAsBytesSync()))))
            .load();
    final own = p.join(root, 'bin', 'cache', 'artifacts', 'material_fonts');
    await font('MaterialIcons', p.join(own, 'MaterialIcons-Regular.otf'));
    for (final f in ['Roboto', 'Segoe UI', 'packages/material_ui/Roboto']) {
      await font(f, r'C:\Windows\Fonts\segoeui.ttf');
    }
    await font('Consolas', r'C:\Windows\Fonts\consola.ttf');
  });

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('dats');
    tmp = Directory(tmp.resolveSymbolicLinksSync());
    Directory(p.join(tmp.path, 'app', 'lib')).createSync(recursive: true);
    Directory(p.join(tmp.path, 'api')).createSync();
    disk('lib/main.dart').writeAsStringSync('void main() {}\n');
    disk('pubspec.yaml').writeAsStringSync('name: app\n');
    File(p.join(tmp.path, 'api', 'Program.cs')).writeAsStringSync('// api\n');
    SharedPreferences.setMockInitialValues({});
    settings = Settings(await SharedPreferences.getInstance());
    state = AppState(settings,
        dataDir: Directory(p.join(tmp.path, 'data', 'chats')),
        findClaude: () => null);
    await state.openFolder(p.join(tmp.path, 'app'));
  });
  tearDown(() async {
    for (final c in state.chats) {
      c.close();
    }
    for (var i = 0;; i++) {
      try {
        return tmp.deleteSync(recursive: true);
      } on FileSystemException {
        if (i == 50) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  });

  Future<void> show(WidgetTester t, {Size size = const Size(1400, 850)}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.reset);
    await t.pumpWidget(RepaintBoundary(child: DatsCodingApp(state)));
    await t.pumpAndSettle();
  }

  /// Lets real work, such as reading a picture, go on for a while.
  Future<void> settle(WidgetTester t, [bool Function()? until]) async {
    for (var i = 0; i < 100; i++) {
      await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump(const Duration(milliseconds: 30));
      if (until == null ? i > 8 : until()) break;
    }
    await t.pumpAndSettle();
  }

  Future<void> shot(WidgetTester t, String name) async {
    expect(t.takeException(), isNull, reason: name);
    if (_shots == null) return;
    final b = t.renderObject<RenderRepaintBoundary>(
        find.byType(RepaintBoundary).first);
    await t.runAsync(() async {
      final image = await b.toImage();
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      File(p.join(_shots!, '$name.png'))
          .writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  ClaudeChat claude() {
    state.newChat('claude');
    return state.chat! as ClaudeChat;
  }

  testWidgets('a second folder is added, shown, and taken off', (t) async {
    await show(t);
    expect(find.text('api'), findsNothing);
    await t.tap(find.byTooltip('Project'));
    await t.pumpAndSettle();
    expect(find.text('Add folder to project…'), findsOne);
    expect(find.text('Refresh files'), findsOne);
    await t.tapAt(const Offset(700, 400));
    expect(state.addFolder(p.join(tmp.path, 'api')), isNull);
    await t.pumpAndSettle();
    expect(find.text('Program.cs'), findsOne);
    expect(find.text('main.dart'), findsNothing);
    await t.tap(find.text('Program.cs'));
    await t.pumpAndSettle();
    expect(state.file!.path, 'api:/Program.cs');
    await shot(t, 'folders');
    await t.tap(find.byTooltip('Remove from project (stays on disk)'));
    await t.pumpAndSettle();
    expect(find.text('Program.cs'), findsNothing);
    expect(state.files, isEmpty);
    expect(File(p.join(tmp.path, 'api', 'Program.cs')).existsSync(), isTrue);
  });

  testWidgets('a right-click opens File Explorer', (t) async {
    final api = p.join(tmp.path, 'api');
    state.addFolder(api);
    final asked = <String>[];
    state.explorer = (full) async => asked.add(full);
    await show(t);
    Future<void> right(Offset at) async {
      await t.tapAt(at, buttons: kSecondaryButton);
      await t.pumpAndSettle();
      expect(find.text('Open in File Explorer'), findsOne);
    }

    Future<void> pick() async {
      await t.tap(find.text('Open in File Explorer'));
      await t.pumpAndSettle();
    }

    final app = state.workspace!.root;
    for (final (at, want) in [
      (t.getCenter(find.text('lib')), p.join(app, 'lib')),
      (t.getCenter(find.text('pubspec.yaml')), p.join(app, 'pubspec.yaml')),
      (t.getCenter(find.text('api')), api),
      (t.getCenter(find.text('Program.cs')), p.join(api, 'Program.cs')),
      (const Offset(100, 700), app), // Below the lines.
      (t.getCenter(find.text('app').first), app),
    ]) {
      await right(at);
      if (want == api) await shot(t, 'explorer');
      await pick();
      expect(asked.last, want);
    }
    expect(asked, hasLength(6));
    // Nothing was opened or unfolded, and the menu can be left.
    expect(state.files, isEmpty);
    expect(find.text('main.dart'), findsNothing);
    await right(t.getCenter(find.text('lib')));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(asked, hasLength(6));

    // From the keyboard.
    for (final shift in [true, false]) {
      Focus.of(t.element(find.text('pubspec.yaml'))).requestFocus();
      await t.pumpAndSettle();
      if (shift) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await t.sendKeyEvent(
          shift ? LogicalKeyboardKey.f10 : LogicalKeyboardKey.contextMenu);
      if (shift) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await t.pumpAndSettle();
      await pick();
      expect(asked.removeLast(), p.join(app, 'pubspec.yaml'));
    }

    // One that is gone gives a message, and leaves the list.
    state.explorer = openInExplorer;
    disk('pubspec.yaml').deleteSync();
    await right(t.getCenter(find.text('pubspec.yaml')));
    await pick();
    await settle(t);
    expect(find.textContaining('is not there any more'), findsOne);
    expect(find.text('pubspec.yaml'), findsNothing);
  });

  testWidgets('the line of a working chat fits in every window', (t) async {
    final c = state.chat! as Agent;
    c.items.addAll([
      UserItem('Build it'),
      for (var i = 0; i < 30; i++)
        AssistantItem()
          ..text = 'Answer $i'
          ..streaming = false,
    ]);
    var now = DateTime(2027);
    Activity.clock = () => now;
    addTearDown(() => Activity.clock = DateTime.now);
    await show(t);
    c
      ..busy = true
      ..work.begin('Running flutter build apk --release --target-platform '
          'android-arm64 --obfuscate --split-debug-info=build/symbols')
      ..work.output('Running Gradle task assembleRelease...')
      ..notifyListeners();
    await t.pump();
    await t.pump();
    // What was last said stays in view.
    expect(find.text('Answer 29').hitTestable(), findsOne);
    final place = t.getTopLeft(find.text('Answer 29'));
    now = now.add(const Duration(seconds: 20));
    await t.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('0:20'), findsOne);
    expect(t.getTopLeft(find.text('Answer 29')), place);
    await shot(t, 'work_dark');
    now = now.add(const Duration(seconds: 75));
    c.work.alive = 'still running';
    await settings.set('dark', false);
    await t.pump(const Duration(milliseconds: 400));
    await t.pumpAndSettle();
    expect(find.textContaining('No news for 1:35, still running'), findsOne);
    await shot(t, 'work_light');
    t.view.physicalSize = const Size(560, 420);
    await t.pump(const Duration(milliseconds: 400));
    await t.pumpAndSettle();
    await shot(t, 'work_narrow');
    c
      ..busy = false
      ..work.end()
      ..notifyListeners();
    await t.pumpAndSettle();
    expect(find.byType(ActivityLine), findsNothing);
  });

  testWidgets('a chat is saved with one button and opened with a click',
      (t) async {
    await show(t);
    final save = find.widgetWithIcon(IconButton, Icons.save_outlined);
    VoidCallback? press() => t.widget<IconButton>(save).onPressed;
    expect(press(), isNull);

    final c = state.chat! as Agent;
    c.items.addAll([
      UserItem('Fix: the start page?'),
      AssistantItem()
        ..text = 'Done.'
        ..streaming = false,
    ]);
    c.history.addAll([
      {'role': 'user', 'content': 'Fix: the start page?'},
      {'role': 'assistant', 'content': 'Done.'},
    ]);
    c
      ..busy = true
      ..notifyListeners();
    await t.pump();
    expect(press(), isNull);
    c
      ..busy = false
      ..notifyListeners();
    await t.pumpAndSettle();

    final box = find.descendant(
        of: find.byType(AlertDialog), matching: find.byType(TextField));
    await t.tap(save);
    await t.pumpAndSettle();
    expect(t.widget<TextField>(box).controller!.text, 'Fix the start page.chat');
    expect(find.textContaining('holds everything in the chat'), findsOne);
    await shot(t, 'save_chat');
    for (final (name, problem) in [
      ('', 'Enter a name.'),
      ('a/b', 'cannot have any of these'),
      ('con', 'keeps the name'),
    ]) {
      await t.enterText(box, name);
      await t.tap(find.text('Save'));
      await t.pumpAndSettle();
      expect(find.textContaining(problem), findsOne, reason: name);
    }
    // Another file is not replaced without a question.
    disk('a.chat').writeAsStringSync('other');
    await t.enterText(box, 'A');
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(find.text('Replace the file?'), findsOne);
    await t.tap(find.text('Cancel').last);
    await t.pumpAndSettle();
    expect(disk('a.chat').readAsStringSync(), 'other');
    await t.enterText(box, 'mine');
    await t.tap(find.text('Save'));
    await settle(t, () => find.textContaining('Saved as').evaluate().isNotEmpty);
    expect(find.textContaining('"*.chat" was added to .gitignore'), findsOne);
    expect(find.text('mine.chat'), findsOne);
    await shot(t, 'saved_chat');

    // Again: no question, unless the file is another one by now.
    await t.tap(save);
    await settle(t, () => find.text('Saved as mine.chat.').evaluate().isNotEmpty);
    expect(box, findsNothing);
    final good = disk('mine.chat').readAsStringSync();
    disk('mine.chat').writeAsStringSync('$good ');
    await t.tap(save);
    await t.pumpAndSettle();
    expect(find.text('Overwrite the newer file?'), findsOne);
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(disk('mine.chat').readAsStringSync(), '$good ');

    // A click opens it in a tab of its own, and the next one goes there.
    final tabs = state.chats.length;
    await t.tap(find.text('mine.chat'));
    await settle(t, () => state.chats.length > tabs);
    expect(state.chat, isNot(same(c)));
    expect(state.chat!.title, 'Fix: the start page?');
    expect(state.files, isEmpty);
    await shot(t, 'opened_chat');
    state.selectChat(c);
    await t.pumpAndSettle();
    await t.tap(find.text('mine.chat'));
    await settle(t);
    expect(state.chats, hasLength(tabs + 1));
    expect(state.chat, isNot(same(c)));

    // One that is no chat can be looked at as text.
    await t.tap(find.text('a.chat'));
    await settle(t, () => find.byType(AlertDialog).evaluate().isNotEmpty);
    expect(find.textContaining('damaged, or not a chat'), findsOne);
    await shot(t, 'bad_chat');
    await t.tap(find.text('Open as text'));
    await t.pumpAndSettle();
    expect(state.file!.text, 'other');
    await t.tapAt(t.getCenter(find.text('mine.chat')), buttons: kSecondaryButton);
    await t.pumpAndSettle();
    await t.tap(find.text('Open as text'));
    await t.pumpAndSettle();
    expect(state.file!.path, 'mine.chat');
    await t.tapAt(t.getCenter(find.text('pubspec.yaml')), buttons: kSecondaryButton);
    await t.pumpAndSettle();
    expect(find.text('Open as text'), findsNothing);
  });

  testWidgets('a right-click makes a subfolder', (t) async {
    final api = p.join(tmp.path, 'api');
    state.addFolder(api);
    for (var i = 0; i < 60; i++) {
      disk('lib/f${'$i'.padLeft(2, '0')}.txt').writeAsStringSync('');
    }
    await show(t);
    Future<void> ask(Offset at) async {
      await t.tapAt(at, buttons: kSecondaryButton);
      await t.pumpAndSettle();
      await t.tap(find.text('New subfolder…'));
      await t.pumpAndSettle();
    }

    final box =
        find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField));
    Future<void> enter(String name) async {
      await t.enterText(box, name);
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
    }

    Color? mark(String name) => t
        .widget<Material>(find
            .ancestor(of: find.text(name), matching: find.byType(Material))
            .first)
        .color;

    // In a folder, which unfolds; the new one is marked and in view.
    await ask(t.getCenter(find.text('lib')));
    await enter('');
    expect(find.text('Enter a name.'), findsOne);
    await enter('F00.TXT');
    expect(find.textContaining('already something called'), findsOne);
    await shot(t, 'new_folder');
    await enter('zz');
    expect(box, findsNothing);
    expect(Directory(disk('lib/zz').path).existsSync(), isTrue);
    expect(find.text('zz').hitTestable(), findsOne);
    expect(mark('zz'), isNot(Colors.transparent));
    await shot(t, 'new_folder_made');
    await t.tap(find.text('zz'));
    await t.pumpAndSettle();
    expect(mark('zz'), Colors.transparent);

    // At a file, it goes beside it; folders come first in the list.
    await ask(t.getCenter(find.text('f00.txt')));
    await enter('aa');
    expect(Directory(disk('lib/aa').path).existsSync(), isTrue);
    expect(find.text('aa').hitTestable(), findsOne);
    await t.tap(find.text('lib'));
    await t.pumpAndSettle();

    // An added folder that is folded up, a file in it, and below the lines.
    await t.tap(find.text('api'));
    await t.pumpAndSettle();
    await ask(t.getCenter(find.text('api')));
    await enter('one');
    expect(Directory(p.join(api, 'one')).existsSync(), isTrue);
    expect(find.text('one'), findsOne);
    await ask(t.getCenter(find.text('Program.cs')));
    await enter('two');
    expect(Directory(p.join(api, 'two')).existsSync(), isTrue);
    await ask(const Offset(100, 700));
    await t.enterText(box, 'top');
    await t.tap(find.text('Create'));
    await t.pumpAndSettle();
    expect(Directory(disk('top').path).existsSync(), isTrue);

    await ask(t.getCenter(find.text('top')));
    await t.enterText(box, 'no');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(box, findsNothing);
    expect(Directory(disk('top').path).listSync(), isEmpty);
  });

  testWidgets('a running command has one line, and closing asks', (t) async {
    await show(t);
    expect(find.text('Stop'), findsNothing);
    disk('s.dart').writeAsStringSync(
        "import 'dart:async';\nvoid main() { print(1); "
        'Timer(const Duration(minutes: 3), () {}); }');
    final command = '& "$dartExe" s.dart';
    final agent = state.chat! as dynamic;
    late BackgroundCommand c;
    await t.runAsync(() async =>
        c = await agent.background.start(command, p.join(tmp.path, 'app')));
    await t.pumpAndSettle();
    expect(find.text(command), findsOne);
    await shot(t, 'running');
    await t.tap(find.byIcon(Icons.close).first);
    await t.pumpAndSettle();
    expect(find.textContaining('This is still running and will be stopped'),
        findsOne);
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(c.running, isTrue);
    await t.tap(find.text('Stop'));
    await settle(t, () => !c.running);
    expect(c.running, isFalse);
    expect(find.text(command), findsNothing);
  });

  testWidgets('the mode of a Claude chat, and its plan', (t) async {
    await show(t);
    expect(find.byKey(const ValueKey('mode')), findsNothing);
    final c = claude();
    await settle(t);
    expect(find.text('Ask first'), findsOne);
    await t.tap(find.byKey(const ValueKey('mode')));
    await t.pumpAndSettle();
    await shot(t, 'modes');
    await t.tap(find.textContaining('Only looks, then shows a plan'));
    await t.pumpAndSettle();
    expect(c.mode, ClaudeMode.plan);
    expect(find.text('Plan'), findsOne);

    final item = ToolItem('ExitPlanMode',
        {'plan': '# Add a login page\n\n1. New file `login.dart`\n2. **Tests**'},
        title: 'Plan', kind: ToolKind.plan)
      ..status = ToolStatus.waiting
      ..canAlways = false
      ..approval = Completer();
    c.items
      ..add(UserItem('Plan a login page'))
      ..add(item);
    state.selectChat(c);
    await t.pumpAndSettle();
    expect(
        find.descendant(
            of: find.byType(Markdown), matching: find.text('Add a login page')),
        findsOne);
    await shot(t, 'plan');
    expect(find.text('Keep planning'), findsOne);
    await t.tap(find.text('Start work'));
    expect(await item.approval!.future, Approval.once);
  });

  testWidgets('images are added, shown, removed, and sent', (t) async {
    late Uint8List red;
    await t.runAsync(() async => red = await picture(600, 300));
    disk('red.png').writeAsBytesSync(red);
    await show(t);
    Future<void> drop(List<String> paths) => t.binding.defaultBinaryMessenger
        .handlePlatformMessage(
            'dats_coding/drop',
            const StandardMethodCodec()
                .encodeMethodCall(MethodCall('files', paths)),
            (_) {});
    // The local chat has no model that can see.
    expect(find.byTooltip('Add images (or paste or drop them)'), findsNothing);
    await drop([disk('red.png').path]);
    await settle(t);
    expect(find.textContaining('cannot look at images'), findsOne);
    expect(find.byTooltip('Remove image'), findsNothing);

    final c = claude();
    await settle(t);
    expect(find.byTooltip('Add images (or paste or drop them)'), findsOne);
    await drop([disk('red.png').path, disk('pubspec.yaml').path]);
    await settle(t, () => find.byTooltip('Remove image').evaluate().isNotEmpty);
    expect(find.textContaining('Only images up to 40 MB'), findsOne);
    expect(find.byTooltip('Remove image'), findsOne);
    await shot(t, 'image_ready');
    await t.tap(find.byTooltip('Remove image'));
    await t.pumpAndSettle();
    expect(find.byTooltip('Remove image'), findsNothing);
    await drop(List.filled(12, disk('red.png').path));
    await settle(t, () => find.byTooltip('Remove image').evaluate().length == 10);
    expect(find.byTooltip('Remove image'), findsNWidgets(10));

    c.items
      ..add(UserItem('What is this?', [
        ChatImage(red, 'png', '1-1.png'),
      ]))
      ..add(AssistantItem()
        ..text = 'A red area with a blue circle.'
        ..streaming = false);
    state.selectChat(c);
    await settle(t);
    await shot(t, 'image_sent');
    await t.tap(find.byTooltip('Show').first);
    await settle(t);
    expect(find.byType(ImageView), findsOne);
    expect(find.textContaining('600 × 300'), findsOne);
    await shot(t, 'image_large');
    await t.tap(find.byTooltip('Close').last);
    await t.pumpAndSettle();
    expect(find.byType(ImageView), findsNothing);
  });

  group('image viewer', () {
    testWidgets('opens from the tree, zooms, moves, and refreshes', (t) async {
      late Uint8List one, two;
      await t.runAsync(() async {
        one = await picture(2000, 1000);
        two = await picture(50, 40);
      });
      disk('a.png').writeAsBytesSync(one);
      await show(t);
      await t.tap(find.text('a.png'));
      await settle(t, () => find.textContaining('2000 ×').evaluate().isNotEmpty);
      expect(find.textContaining('2000 × 1000'), findsOne);
      expect(find.byTooltip('Send'), findsOne);
      expect(find.text('Save'), findsNothing);
      await shot(t, 'viewer');
      Rect shown() => t.getRect(find.descendant(
          of: find.byType(ImageView), matching: find.byType(RawImage)));
      final whole = shown();
      expect(whole.width, lessThanOrEqualTo(t.getSize(find.byType(ImageView)).width));

      final middle = t.getCenter(find.byType(ImageView));
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      final mouse = TestPointer(1, PointerDeviceKind.mouse)..hover(middle);
      for (var i = 0; i < 8; i++) {
        await t.sendEventToBinding(mouse.scroll(const Offset(0, -100)));
      }
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pumpAndSettle();
      final large = shown();
      expect(large.width, greaterThan(whole.width * 3));
      await t.dragFrom(middle, const Offset(80, 0));
      await t.pumpAndSettle();
      expect(shown().left, greaterThan(large.left + 40));
      await t.tap(find.byTooltip('Fit in the window'));
      await t.pumpAndSettle();
      expect(shown().width, closeTo(whole.width, 1));
      await t.tap(find.byTooltip('Larger (Ctrl+wheel)'));
      await t.pumpAndSettle();
      expect(shown().width, greaterThan(whole.width));
      await t.tap(find.byTooltip('Smaller (Ctrl+wheel)'));
      await t.pumpAndSettle();
      expect(shown().width, closeTo(whole.width, 1));

      disk('a.png').writeAsBytesSync(two);
      state.filesChanged();
      await settle(t, () => find.textContaining('50 × 40').evaluate().isNotEmpty);
      expect(find.textContaining('50 × 40'), findsOne);
      expect(state.unsaved, isEmpty);
      disk('a.png').deleteSync();
      state.filesChanged();
      await t.pumpAndSettle();
      expect(state.files, isEmpty);
    });

    testWidgets('says when an image is damaged or too large', (t) async {
      disk('bad.png').writeAsStringSync('not a picture');
      disk('huge.png').writeAsBytesSync(hugePng);
      final f = disk('big.bmp').openSync(mode: FileMode.write)
        ..truncateSync(41 * 1024 * 1024)
        ..closeSync();
      expect(f, isNotNull);
      expect(state.openFile('big.bmp'), contains('larger than 40 MB'));
      state.openFile('bad.png');
      await show(t);
      await settle(t, () => find.textContaining('damaged').evaluate().isNotEmpty);
      expect(find.textContaining('damaged'), findsOne);
      state.openFile('huge.png');
      await settle(t,
          () => find.textContaining('too large to show').evaluate().isNotEmpty);
      expect(find.textContaining('30000 × 30000'), findsOne);
    });

    testWidgets('knows each kind', (t) async {
      final all = {'a.bmp': bmp, 'b.ico': ico, 'c.gif': gif, 'd.webp': webp};
      for (final MapEntry(:key, :value) in all.entries) {
        disk(key).writeAsBytesSync(value);
        expect(state.openFile(key), isNull);
      }
      await show(t);
      for (final f in [...state.files]) {
        state.selectFile(f);
        await settle(t);
        expect(find.textContaining(' × '), findsOne, reason: f.path);
        expect(find.textContaining('damaged'), findsNothing, reason: f.path);
        expect(t.takeException(), isNull);
      }
    });
  });

  testWidgets('light and narrow windows', (t) async {
    late Uint8List red;
    await t.runAsync(() async => red = await picture(600, 300));
    disk('red.png').writeAsBytesSync(red);
    state.addFolder(p.join(tmp.path, 'api'));
    state.openFile('red.png');
    final c = claude();
    c.items.add(UserItem('Look', [ChatImage(red, 'png', '1-1.png')]));
    settings.set('dark', false);
    await show(t);
    await settle(t);
    await shot(t, 'light');
    await show(t, size: const Size(720, 600));
    await settle(t);
    await shot(t, 'narrow');
  });

  testWidgets('the motto is on the About page', (t) async {
    await show(t);
    unawaited(showDialog<void>(
        context: t.element(find.byType(Scaffold).first),
        builder: (_) => const AboutAppDialog()));
    await t.pumpAndSettle();
    expect(find.text('Avoid clutter, keep it simple!'), findsOne);
    await shot(t, 'about');
  });
}
