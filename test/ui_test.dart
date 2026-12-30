import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/gestures.dart' show PointerDeviceKind, kMiddleMouseButton;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dats_coding/app_state.dart';
import 'package:dats_coding/app_state.dart' as app show Link;
import 'package:dats_coding/core/lm_client.dart';
import 'package:dats_coding/core/settings.dart';
import 'package:dats_coding/main.dart';
import 'package:dats_coding/ui/chat.dart';
import 'package:dats_coding/ui/editor.dart';
import 'package:dats_coding/ui/split.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Directory tmp;
  late AppState state;
  File disk(String name) => File(p.join(tmp.path, name));
  List<String> tabs() => [for (final f in state.files) f.path];

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('dats');
    for (final n in ['a.txt', 'b.txt', 'c.txt']) {
      disk(n).writeAsStringSync('$n\n');
    }
    SharedPreferences.setMockInitialValues({});
    state = AppState(Settings(await SharedPreferences.getInstance()));
    await state.openFolder(tmp.path);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  group('open files', () {
    test('open once, switch, and close to a neighbour', () {
      for (final n in ['a.txt', 'b.txt', 'c.txt', 'a.txt']) {
        expect(state.openFile(n), isNull);
      }
      expect(tabs(), ['a.txt', 'b.txt', 'c.txt']);
      expect(state.file!.path, 'a.txt');
      state.cycleFile(-1);
      expect(state.file!.path, 'c.txt');
      state.cycleFile(1);
      expect(state.file!.path, 'a.txt');
      state.closeFile(state.file!);
      expect(state.file!.path, 'b.txt');
      state.closeFile(state.files.last);
      expect(state.file!.path, 'b.txt');
      state.closeFile(state.file!);
      expect(state.file, isNull);
      expect(state.openFile('nope.txt'), isNotNull);
      expect(state.files, isEmpty);
    });

    test('follow the disk, except for unsaved edits', () {
      for (final n in ['a.txt', 'b.txt', 'c.txt']) {
        state.openFile(n);
      }
      final [a, b, c] = [...state.files];
      state.editFile(b, 'mine');
      state.editFile(c, 'mine too');
      disk('a.txt').writeAsStringSync('new');
      disk('b.txt').writeAsStringSync('new');
      disk('c.txt').deleteSync();
      state.filesChanged();
      expect(a.text, 'new');
      expect(a.dirty, isFalse);
      expect(b.text, 'mine');
      expect(state.diskChanged(b), isTrue);
      expect(c.text, 'mine too');
      expect(state.diskChanged(c), isTrue);
      expect(state.unsaved, [b, c]);

      disk('a.txt').deleteSync();
      state.filesChanged();
      expect(tabs(), ['b.txt', 'c.txt']);
      expect(state.saveFile(b), isNull);
      expect(disk('b.txt').readAsStringSync(), 'mine');
      expect(state.unsaved, [c]);
    });

    test('labels tell files with the same name apart', () {
      expect(tabLabels(['a.txt', 'lib/b.txt']), ['a.txt', 'b.txt']);
      expect(tabLabels(['i.dart', 'x/i.dart', 'q/y/i.dart', 'r/y/i.dart']),
          ['i.dart', 'x/i.dart', 'q/y/i.dart', 'r/y/i.dart']);
    });
  });

  test('panes keep their minimum widths', () {
    for (final total in [1600.0, 1000.0, 760.0]) {
      for (final share in [0.0, 0.4, 1.0]) {
        for (final tree in [0.0, 240.0, 5000.0]) {
          final w = PaneWidths(total, tree: tree, editorShare: share);
          expect(w.chat, greaterThanOrEqualTo(320));
          expect(w.editor, greaterThanOrEqualTo(260));
          expect(w.tree, greaterThanOrEqualTo(140));
          expect(w.tree + w.chat + w.editor + 16, closeTo(total, 0.01));
        }
      }
    }
    for (final total in [0.0, 5.0, 300.0]) {
      final w = PaneWidths(total, tree: 240, editorShare: 0.4);
      expect([w.tree, w.chat, w.editor], everyElement(greaterThanOrEqualTo(0)));
    }
  });

  group('window', () {
    Future<void> show(WidgetTester t, {double width = 1400}) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = Size(width, 800);
      addTearDown(t.view.reset);
      await t.pumpWidget(DatsCodingApp(state));
      await t.pumpAndSettle();
    }

    Finder tab(String name) =>
        find.descendant(of: find.byType(Editor), matching: find.text(name));
    Finder tree(String name) => find.text(name).first;
    Finder field() => find.descendant(
        of: find.byType(Editor), matching: find.byType(EditableText));
    EditableText shown(WidgetTester t) => t.widget<EditableText>(field());
    double editorWidth(WidgetTester t) => t.getSize(find.byType(Editor)).width;
    Future<void> keys(WidgetTester t, LogicalKeyboardKey key,
        {bool shift = false}) async {
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      if (shift) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await t.sendKeyEvent(key);
      if (shift) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pumpAndSettle();
    }

    testWidgets('a tab keeps its text, undo, cursor, and scroll', (t) async {
      disk('b.txt').writeAsStringSync('line\n' * 300);
      await show(t);
      await t.tap(tree('a.txt'));
      await t.pumpAndSettle();
      await t.tap(tree('b.txt'));
      await t.pumpAndSettle();
      expect(shown(t).focusNode.hasFocus, isTrue);
      await t.pump(const Duration(seconds: 1));
      await t.enterText(field(), 'X${'line\n' * 300}');
      await t.pump(const Duration(seconds: 1));
      shown(t).controller.selection = const TextSelection.collapsed(offset: 7);
      shown(t).scrollController!.jumpTo(500);
      await t.pumpAndSettle();

      await t.tap(tab('a.txt'));
      await t.pumpAndSettle();
      expect(shown(t).controller.text, 'a.txt\n');
      // Closing an earlier tab must not disturb the later one.
      await keys(t, LogicalKeyboardKey.keyW);
      expect(tabs(), ['b.txt']);
      expect(shown(t).controller.text, startsWith('Xline'));
      expect(shown(t).controller.selection.baseOffset, 7);
      expect(shown(t).scrollController!.offset, 500);
      await keys(t, LogicalKeyboardKey.keyZ);
      expect(shown(t).controller.text, 'line\n' * 300);
      expect(state.unsaved, isEmpty);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('keys and middle-click work on tabs', (t) async {
      await show(t);
      for (final n in ['a.txt', 'b.txt', 'c.txt']) {
        await t.tap(tree(n));
        await t.pumpAndSettle();
      }
      await keys(t, LogicalKeyboardKey.tab);
      expect(state.file!.path, 'a.txt');
      await keys(t, LogicalKeyboardKey.tab, shift: true);
      expect(state.file!.path, 'c.txt');
      await t.enterText(field(), 'saved');
      await t.pumpAndSettle();
      // Still works when no text field has the keyboard.
      shown(t).focusNode.unfocus();
      await t.pumpAndSettle();
      await keys(t, LogicalKeyboardKey.keyS);
      expect(disk('c.txt').readAsStringSync(), 'saved');
      await t.tap(tab('a.txt'), buttons: kMiddleMouseButton);
      await t.pumpAndSettle();
      expect(tabs(), ['b.txt', 'c.txt']);
      await t.tap(find.byKey(const ValueKey('close b.txt')));
      await t.pumpAndSettle();
      expect(tabs(), ['c.txt']);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('a reload shows, and does not take the keyboard', (t) async {
      await show(t);
      await t.tap(tree('a.txt'));
      await t.pumpAndSettle();
      await t.tap(tree('b.txt'));
      await t.pumpAndSettle();
      final chat = find.descendant(
          of: find.byType(ChatPane), matching: find.byType(EditableText));
      await t.tap(chat.last);
      await t.pumpAndSettle();
      disk('a.txt').writeAsStringSync('from the model');
      disk('b.txt').deleteSync();
      state.filesChanged();
      await t.pumpAndSettle();
      expect(shown(t).controller.text, 'from the model');
      expect(shown(t).focusNode.hasFocus, isFalse);
      expect(t.widget<EditableText>(chat.last).focusNode.hasFocus, isTrue);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('asks before edits are lost', (t) async {
      await show(t);
      for (final n in ['a.txt', 'b.txt']) {
        await t.tap(tree(n));
        await t.pumpAndSettle();
        await t.enterText(field(), 'mine');
        await t.pumpAndSettle();
      }
      expect(find.byType(AlertDialog), findsNothing);

      await keys(t, LogicalKeyboardKey.keyW);
      expect(find.textContaining('b.txt has changes'), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(tabs(), ['a.txt', 'b.txt']);

      final quit = t.binding.handleRequestAppExit();
      await t.pumpAndSettle();
      expect(find.textContaining('a.txt\nb.txt'), findsOneWidget);
      // Asking again while the question is open must not stack a second one.
      expect(await t.binding.handleRequestAppExit(), AppExitResponse.cancel);
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      await t.tap(find.text('Discard'));
      await t.pumpAndSettle();
      expect(await quit, AppExitResponse.exit);
    });

    testWidgets('warns before saving over a newer file', (t) async {
      await show(t);
      await t.tap(tree('a.txt'));
      await t.pumpAndSettle();
      await t.enterText(field(), 'mine');
      await t.pumpAndSettle();
      disk('a.txt').writeAsStringSync('newer');
      await t.tap(find.text('Save'));
      await t.pumpAndSettle();
      expect(disk('a.txt').readAsStringSync(), 'newer');
      await t.tap(find.text('Overwrite'));
      await t.pumpAndSettle();
      expect(disk('a.txt').readAsStringSync(), 'mine');
    });

    testWidgets('dividers drag, clamp, save once, and reset', (t) async {
      state.openFile('a.txt');
      await show(t);
      final prefs = await SharedPreferences.getInstance();
      final handle = find.byKey(const ValueKey('editor handle'));
      expect(editorWidth(t), closeTo(560, 0.01));

      final g = await t.startGesture(t.getCenter(handle),
          kind: PointerDeviceKind.mouse);
      // Drawn after every movement, as in the real window.
      for (var i = 0; i < 10; i++) {
        await g.moveBy(const Offset(-10, 0));
        await t.pump(const Duration(milliseconds: 40));
      }
      expect(editorWidth(t), closeTo(660, 0.01));
      expect(prefs.getDouble('editorShare'), isNull);
      await g.up();
      await t.pumpAndSettle();
      expect(prefs.getDouble('editorShare'), closeTo(660 / 1400, 0.001));
      expect(editorWidth(t), closeTo(660, 0.01));

      await t.drag(handle, const Offset(-2000, 0),
          kind: PointerDeviceKind.mouse);
      await t.pumpAndSettle();
      expect(t.getSize(find.byType(ChatPane)).width, closeTo(320, 0.01));
      t.view.physicalSize = const Size(900, 800);
      await t.pumpAndSettle();
      expect(t.getSize(find.byType(ChatPane)).width, closeTo(320, 0.01));
      t.view.physicalSize = const Size(1400, 800);
      await t.pumpAndSettle();
      await t.drag(handle, const Offset(2000, 0),
          kind: PointerDeviceKind.mouse);
      await t.pumpAndSettle();
      expect(editorWidth(t), closeTo(260, 0.01));

      await t.tap(handle);
      await t.pump(const Duration(milliseconds: 80));
      await t.tap(handle);
      await t.pumpAndSettle();
      expect(prefs.getDouble('editorShare'), isNull);
      expect(editorWidth(t), closeTo(560, 0.01));

      await t.drag(find.byKey(const ValueKey('tree handle')),
          const Offset(60, 0), kind: PointerDeviceKind.mouse);
      await t.pumpAndSettle();
      expect(prefs.getDouble('treeWidth'), closeTo(300, 0.01));
    });

    testWidgets('the bar shows only what needs attention', (t) async {
      await show(t);
      Future<void> use(LmModel m) async {
        state.models = [m];
        state.link = app.Link.online;
        await state.settings.set('model', m.id);
        await t.pumpAndSettle();
      }

      await use(LmModel(
          id: 'm', loaded: true, contextLength: 32768, maxContextLength: 65536));
      expect(find.textContaining('m is'), findsNothing);
      await use(LmModel(id: 'm', maxContextLength: 65536));
      expect(find.text('m is not loaded.'), findsOneWidget);
      await use(LmModel(
          id: 'm', loaded: true, contextLength: 4096, maxContextLength: 65536));
      expect(find.textContaining('only 4096 tokens'), findsOneWidget);
      state.link = app.Link.offline;
      state.filesChanged();
      await t.pumpAndSettle();
      expect(find.text('Try again'), findsOneWidget);
    });

    testWidgets('many tabs scroll to the active one', (t) async {
      for (var i = 0; i < 30; i++) {
        disk('file$i.txt').writeAsStringSync('$i');
        state.openFile('file$i.txt');
      }
      await show(t);
      bool visible(String n) => t
          .getRect(find.byType(Editor))
          .contains(t.getCenter(tab(n)));
      expect(visible('file29.txt'), isTrue);
      expect(visible('file0.txt'), isFalse);
      state.selectFile(state.files.first);
      await t.pumpAndSettle();
      expect(visible('file0.txt'), isTrue);
    });
  });
}
