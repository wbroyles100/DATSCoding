import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dats_coding/app_state.dart';
import 'package:dats_coding/core/settings.dart';
import 'package:dats_coding/main.dart';
import 'package:dats_coding/ui/code_gutter.dart';
import 'package:dats_coding/ui/code_language.dart';
import 'package:dats_coding/ui/code_text.dart';
import 'package:dats_coding/ui/code_view.dart';
import 'package:dats_coding/ui/editor.dart';
import 'package:dats_coding/ui/theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'theme_test.dart' show contrast;

const samples = {
  'a.dart': "import 'x.dart';\n\n/// Doc.\nclass A<T> {\n  final s = 'v \${1 + 2} \$x';\n  int f() {\n    return 0x1F; // readonly\n  }\n}\n",
  'a.cs': 'using System;\nnamespace N {\n\tpublic class A {\n\t\tstring s = \$"x {1} \\"";\n\t\t// readonly\n\t\t#region r\n\t\tvoid F() { }\n\t}\n}\n',
  'a.csproj':
      '<Project Sdk="x">\n  <!-- c -->\n  <A B="1">t &amp; u</A>\n</Project>\n',
  'a.html': '<html><style>a { color: red; }</style>\n<script>let a = "</b>";</script>\n<p>x</p></html>',
  'a.json': '{\n  "a": [1, 2.5e3, null],\n  "b": {"c": "d\\n"}\n}\n',
  'a.yaml': 'a: 1\nb:\n  - "x" # readonly\n  - y: &z |\n      text\n',
  'a.js': 'const f = (a) => { return /x[/]/g.test(`\${a}`); }; // readonly\n',
  'a.ts': 'interface A<T> { b?: string }\nexport const x: A<number> = {};\n',
  'a.py': '# readonly\ndef f(a):\n    """doc"""\n    if a:\n        return f"{a}"\n\nclass B:\n    pass\n',
  'a.cpp':
      '#include <x>\ntemplate <class T> int f(T* a) { return a->b; /* c */ }\n',
  'a.java': 'import a.b;\n\n@X public class A {\n  int f() { return 1; } // readonly\n}\n',
  'a.kt': 'fun f(a: Int?) = "x \$a \${a!!}"\n',
  'a.go': 'package a\n\nfunc f() {\n\tx := `raw`\n\t_ = x // readonly\n}\n',
  'a.rs': "fn f<'a>(x: &'a str) -> u8 { b'x' }\n",
  'a.css': 'a:hover, .b #c[d="e"] { color: #fff; }\n@media x { }\n',
  'a.sql': "SELECT a FROM b WHERE c = 'd' -- readonly\n;\n",
  'a.ps1':
      'function F(\$a) { if (\$a -eq "x \$b") { Get-Item . } } # readonly\n',
  'a.sh': 'if [ "\$a" = \'b\' ]; then echo \$(ls); fi # readonly\n',
  'a.md': '# T\n\n- *a* **b** `c`\n\n```\ncode\n```\n<b>x</b> [l](u)\n',
  'Makefile': 'all:\n\techo hi\n',
  'a.txt': 'just text { \n',
  'broken.dart': "class { { ( [ ' unfinished \n /* never \${",
  'broken.cs': '}}} ) " \n #if \n /*',
  'broken.xml': '<a <b "\n</c> <!-- ',
  'broken.json': '{"a": [ } "',
  'broken.py': "def (:\n\t  '''\n",
};

void main() {
  setUpAll(() async {
    // The font the app uses, so that sizes are real.
    final font = File('C:/Windows/Fonts/consola.ttf');
    if (!font.existsSync()) return;
    final bytes = font.readAsBytesSync();
    await (FontLoader(
      'Consolas',
    )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
  });

  CodeText open(String name, [String? text]) {
    final c = CodeText(text ?? samples[name]!, CodeLanguage.of(name));
    addTearDown(c.dispose);
    return c;
  }

  void at(CodeText c, int from, [int? to]) =>
      c.selection = TextSelection(baseOffset: from, extentOffset: to ?? from);

  group('text', () {
    test('is kept exactly, also through random edits and undo', () {
      final random = Random(7);
      const bits = [
        'a',
        ' ',
        '\n',
        '\t',
        '{',
        '}',
        '(',
        '"',
        "'",
        '/',
        '*',
        '#',
        '\n\n',
        '😀',
        'é',
        '// readonly',
        '<',
        '\f',
        'word word',
      ];
      for (final MapEntry(key: name, value: text) in samples.entries) {
        final c = open(name);
        expect(c.fullText, text, reason: name);
        expect(c.text, text, reason: name);
        var want = text;
        final past = <String>[];
        for (var i = 0; i < 120; i++) {
          final a = random.nextInt(want.length + 1);
          final b = min(want.length, a + (i.isEven ? 0 : random.nextInt(6)));
          final s = random.nextInt(4) == 0
              ? ''
              : bits[random.nextInt(bits.length)];
          // A closing brace may move to the left.
          if (s == '}' &&
              want.substring(0, a).split('\n').last.trim().isEmpty) {
            continue;
          }
          final next = want.replaceRange(a, b, s);
          at(c, a, b);
          c.value = TextEditingValue(
            text: next,
            selection: TextSelection.collapsed(offset: a + s.length),
          );
          expect(c.fullText, next, reason: '$name, edit $i');
          expect(c.text, next, reason: '$name, edit $i');
          if (next != want) past.add(want);
          want = next;
        }
        for (final before in past.reversed.take(40)) {
          c.historyController.undo();
          expect(c.fullText, before, reason: name);
        }
        for (var i = 0; i < 40; i++) {
          c.historyController.redo();
        }
        expect(c.fullText, want, reason: name);
      }
    });

    test('undo steps over cursor movements, and stops at the start', () {
      final c = open('a.dart', 'ab\n');
      c.historyController.undo();
      expect(c.fullText, 'ab\n');
      at(c, 2);
      c.onEnterKeyAction();
      at(c, 0);
      at(c, 1);
      c.historyController.undo();
      expect(c.fullText, 'ab\n');
      at(c, 1);
      c.historyController.undo();
      expect((c.fullText, c.selection.baseOffset), ('ab\n', 1));
    });

    test('folded parts stay in the file', () {
      final c = open('a.dart');
      final all = c.fullText;
      c.foldAt(3);
      expect(c.text, isNot(contains('return')));
      expect(c.fullText, all);
      // Typing above and below keeps them, and so does a reload.
      at(c, 0);
      c.value = c.value.replaced(const TextRange(start: 0, end: 0), 'x');
      expect(c.fullText, 'x$all');
      final end = c.text.length;
      at(c, end);
      c.value = c.value.replaced(TextRange(start: end, end: end), 'y');
      expect(c.fullText, 'x${all}y');
      expect(c.text, isNot(contains('return')));
      c.reload('$all// more\n');
      expect(c.fullText, '$all// more\n');
      c.historyController.undo();
      expect(c.fullText, 'x${all}y');
      // Everything selected is everything, not only what is shown.
      at(c, 0, c.text.length);
      c.value = const TextEditingValue(
        selection: TextSelection.collapsed(offset: 0),
      );
      expect(c.fullText, '');
    });

    test('pasted Windows line ends become ordinary ones', () {
      final c = open('a.cs', 'ab');
      at(c, 1);
      c.value = const TextEditingValue(
        text: 'ax\r\ny\r\nb',
        selection: TextSelection.collapsed(offset: 7),
      );
      expect((c.fullText, c.selection.baseOffset), ('ax\ny\nb', 5));
    });

    test('a failure hands the whole text over', () {
      final c = open('a.dart');
      String? got;
      c.onFailure = (t) => got = t;
      c.foldAt(3);
      c.addListener(() => throw StateError('test'));
      // Listener errors are caught by Flutter; an edit still goes through.
      final was = FlutterError.onError;
      FlutterError.onError = (_) {};
      c.value = c.value.replaced(const TextRange(start: 0, end: 0), 'x');
      FlutterError.onError = was;
      expect(got ?? c.fullText, 'x${samples['a.dart']}');
    });
  });

  group('typing', () {
    test('finds how a file is indented', () {
      String indent(String name, String text) =>
          CodeLanguage.of(name).indentOf(text);
      expect(indent('a.dart', ''), '  ');
      expect(indent('a.cs', ''), '    ');
      expect(indent('a.go', ''), '\t');
      expect(indent('sub/Makefile', ''), '\t');
      expect(indent('a.cs', samples['a.cs']!), '\t');
      expect(indent('a.cs', 'a\n  b\n    c\n  d\n'), '  ');
      expect(indent('a.dart', 'a\n    b\n        c\n'), '    ');
      expect(indent('a.js', '/**\n * x\n * y\n */\n'), '  ');
    });

    test('Tab, Enter, and } follow the file', () {
      final d = open('a.dart', 'f() {');
      at(d, 5);
      d.onEnterKeyAction();
      expect(d.fullText, 'f() {\n  ');
      d.value = d.value.replaced(TextRange.collapsed(d.text.length), '}');
      expect(d.fullText, 'f() {\n}');
      // The same when it takes as many characters as it adds.
      final four = open('a.cs', 'if {\n    ');
      at(four, four.text.length);
      four.value = four.value.replaced(
        TextRange.collapsed(four.text.length),
        '}',
      );
      expect(four.fullText, 'if {\n}');
      at(d, 0, d.text.length);
      d.onTabKeyAction();
      expect(d.fullText, '  f() {\n  }');
      d.outdentSelection();
      expect(d.fullText, 'f() {\n}');
      at(d, 1);
      d.onTabKeyAction();
      expect(d.fullText, 'f () {\n}');

      final g = open('a.go', 'func f() {\n\tif x {');
      at(g, g.text.length);
      g.onEnterKeyAction();
      expect(g.fullText, 'func f() {\n\tif x {\n\t\t');
      g.onTabKeyAction();
      expect(g.fullText, endsWith('\n\t\t\t'));

      final y = open('a.py', '\tif a:');
      at(y, y.text.length);
      y.onEnterKeyAction();
      expect(y.fullText, '\tif a:\n\t\t');
    });

    test('comments go on and off', () {
      final c = open('a.cs', '\ta;\n\n\t\tb;\n');
      at(c, 0, c.text.length);
      c.commentOutOrUncommentSelection();
      expect(c.fullText, '\t// a;\n\n\t// \tb;\n');
      c.commentOutOrUncommentSelection();
      expect(c.fullText, '\ta;\n\n\t\tb;\n');
    });
  });

  test('every language has colors, also in broken code', () {
    for (final name in samples.keys) {
      if (CodeLanguage.of(name).mode == null) {
        expect(name, anyOf('Makefile', 'a.txt'));
        continue;
      }
      final nodes = open(name).code.highlighted!.nodes!;
      expect(
        nodes.any((n) => n.className != null || n.children != null),
        isTrue,
        reason: name,
      );
    }
    // What the highlighter calls illegal is ordinary C#.
    final c = open(
      'b.cs',
      'class A<T> where T : new() {\n'
          '  global::System.Int32 x = \$"a {1}".Length;\n}\n',
    );
    expect(c.code.highlighted!.nodes!.length, greaterThan(3));
    expect(c.code.foldableBlocks, isNotEmpty);
  });

  test('code is readable in both themes', () {
    for (final b in Brightness.values) {
      final s = appTheme(b).colorScheme;
      final back = b == Brightness.dark ? s.surface : s.surfaceContainerLowest;
      codeColors(b).styles.forEach((name, style) {
        final c = style.color;
        if (c == null) return;
        expect(contrast(c, back), greaterThan(4.5), reason: '$b $name');
      });
    }
  });

  group('window', () {
    late Directory tmp;
    late AppState state;
    late Settings settings;
    final onWindows = TargetPlatformVariant.only(TargetPlatform.windows);
    File disk(String name) => File(p.join(tmp.path, name));

    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('dats');
      SharedPreferences.setMockInitialValues({});
      settings = Settings(await SharedPreferences.getInstance());
      state = AppState(settings);
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    Finder field() => find.descendant(
      of: find.byType(CodeView),
      matching: find.byWidgetPredicate(
        (w) => w is EditableText && w.controller is CodeText,
      ),
    );
    CodeText code(WidgetTester t) =>
        t.widget<CodeView>(find.byType(CodeView)).text;

    Future<void> show(WidgetTester t, String name, List<int> bytes) async {
      disk(name).writeAsBytesSync(bytes);
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1400, 800);
      addTearDown(t.view.reset);
      await state.openFolder(tmp.path);
      await t.pumpWidget(DatsCodingApp(state));
      await t.pumpAndSettle();
      await t.tap(find.text(name).first);
      await t.pumpAndSettle();
    }

    Future<void> press(
      WidgetTester t,
      LogicalKeyboardKey key, {
      bool ctrl = true,
      bool shift = false,
    }) async {
      if (ctrl) await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      if (shift) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await t.sendKeyEvent(key);
      if (shift) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      if (ctrl) await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pumpAndSettle();
    }

    for (final (what, name, text) in [
      (
        'tabs and trailing spaces',
        'a.cs',
        'class A  \r\n{\r\n\tint a;\t \r\n}\r\n',
      ),
      ('a mark at the start', 'a.csproj', '\uFEFF<A>\r\n\t<B />\r\n</A>'),
      ('no last line end', 'Makefile', 'a:\n\tb'),
      ('emoji and a form feed', 'a.py', '# 😀 é\n\f\nx = "👩‍👩‍👧"\n'),
      ('broken code', 'a.dart', "class { ( ' \n /* \${"),
      ('nothing', 'a.json', ''),
    ]) {
      testWidgets('a file with $what is saved as it was', (t) async {
        final bytes = utf8.encode(text);
        await show(t, name, bytes);
        expect(find.byType(CodeView), findsOneWidget);
        expect(state.unsaved, isEmpty);
        await t.pump(const Duration(seconds: 1));
        expect(state.unsaved, isEmpty);

        final c = code(t);
        final was = c.fullText;
        at(c, 0);
        await t.enterText(field(), 'x$was');
        await t.pumpAndSettle();
        expect(state.unsaved, hasLength(1));
        await press(t, LogicalKeyboardKey.keyS);
        final bom = text.startsWith('\uFEFF');
        expect(
          disk(name).readAsBytesSync(),
          utf8.encode(bom ? '\uFEFFx${text.substring(1)}' : 'x$text'),
        );
        await press(t, LogicalKeyboardKey.keyZ);
        expect(c.fullText, was);
        expect(state.unsaved, hasLength(1));
        await press(t, LogicalKeyboardKey.keyS);
        expect(disk(name).readAsBytesSync(), bytes);
        await press(t, LogicalKeyboardKey.keyY);
        expect(c.fullText, 'x$was');
      }, variant: onWindows);
    }

    testWidgets('keys work in the code', (t) async {
      await show(t, 'a.dart', utf8.encode('void f() {\n  a();\n}\n'));
      final c = code(t);
      at(c, 10);
      await press(t, LogicalKeyboardKey.enter, ctrl: false);
      expect(c.fullText, 'void f() {\n  \n  a();\n}\n');
      await press(t, LogicalKeyboardKey.tab, ctrl: false);
      expect(c.fullText, startsWith('void f() {\n    \n'));
      await press(t, LogicalKeyboardKey.tab, ctrl: false, shift: true);
      expect(c.fullText, startsWith('void f() {\n  \n'));
      await press(t, LogicalKeyboardKey.slash);
      at(c, 14);
      await press(t, LogicalKeyboardKey.slash);
      expect(c.fullText, contains('  // a();'));
      while (state.unsaved.isNotEmpty) {
        await press(t, LogicalKeyboardKey.keyZ);
      }
      expect(c.fullText, 'void f() {\n  a();\n}\n');

      // Folding does not count as an edit, and the whole file is saved.
      c.foldAt(0);
      await t.pumpAndSettle();
      expect(c.text, isNot(contains('a();')));
      expect(state.unsaved, isEmpty);
      at(c, 0);
      await t.enterText(field(), 'x${c.text}');
      await press(t, LogicalKeyboardKey.keyS);
      expect(disk('a.dart').readAsStringSync(), 'xvoid f() {\n  a();\n}\n');
      await press(t, LogicalKeyboardKey.keyW);
      expect(state.files, isEmpty);
      await t.pump(const Duration(seconds: 6));
    }, variant: onWindows);

    testWidgets('Ctrl+F searches in the file', (t) async {
      await show(t, 'a.cs', utf8.encode('one two\none\n'));
      final c = code(t);
      await press(t, LogicalKeyboardKey.keyF);
      final box = find.descendant(
        of: find.byType(Editor),
        matching: find.byType(EditableText),
      );
      expect(box, findsNWidgets(2));
      final search = box
          .evaluate()
          .map((e) => e.widget as EditableText)
          .firstWhere((e) => e.controller != c);
      expect(search.focusNode.hasFocus, isTrue);
      await t.enterText(find.byWidget(search), 'one');
      await t.pumpAndSettle();
      expect(find.text('1 / 2'), findsOneWidget);
      expect(c.selection, const TextSelection(baseOffset: 0, extentOffset: 3));
      await press(t, LogicalKeyboardKey.enter, ctrl: false);
      expect(find.text('2 / 2'), findsOneWidget);
      expect(c.selection, const TextSelection(baseOffset: 8, extentOffset: 11));
      expect(c.fullText, 'one two\none\n');
      await press(t, LogicalKeyboardKey.escape, ctrl: false);
      expect(box, findsOneWidget);
      expect(t.widget<EditableText>(field()).focusNode.hasFocus, isTrue);
      // With the search open, a tab can be left and closed.
      await press(t, LogicalKeyboardKey.keyF);
      await press(t, LogicalKeyboardKey.keyW);
      expect(state.files, isEmpty);
    }, variant: onWindows);

    testWidgets('a change by a model shows, and can be undone', (t) async {
      await show(t, 'a.dart', utf8.encode('void f() {\n  a();\n}\n'));
      final c = code(t);
      at(c, 13);
      disk('a.dart').writeAsStringSync('void f() {\n  b();\n}\n');
      state.filesChanged();
      await t.pumpAndSettle();
      expect(c.fullText, contains('b();'));
      expect(c.selection.baseOffset, 13);
      expect(state.unsaved, isEmpty);
      await press(t, LogicalKeyboardKey.keyZ);
      expect(c.fullText, contains('a();'));
      expect(state.unsaved, hasLength(1));
      // Unsaved text stays.
      disk('a.dart').writeAsStringSync('newer');
      state.filesChanged();
      await t.pumpAndSettle();
      expect(c.fullText, contains('a();'));
    }, variant: onWindows);

    testWidgets('long files use the plain editor', (t) async {
      final long = 'int a;\n' * 5000;
      await show(t, 'a.cs', utf8.encode(long));
      expect(find.byType(CodeView), findsNothing);
      expect(find.textContaining('Long file'), findsOneWidget);
      final box = find.descendant(
        of: find.byType(Editor),
        matching: find.byType(EditableText),
      );
      final c = t.widget<EditableText>(box).controller;
      expect(c.text, long);
      c.selection = const TextSelection.collapsed(offset: 0);
      await press(t, LogicalKeyboardKey.tab, ctrl: false);
      await press(t, LogicalKeyboardKey.keyS);
      expect(disk('a.cs').readAsStringSync(), '    $long');

      // A file that becomes long moves over with its text and cursor.
      disk('b.cs').writeAsStringSync('b\n');
      state.filesChanged();
      await t.pumpAndSettle();
      await t.tap(find.text('b.cs').first);
      await t.pumpAndSettle();
      expect(find.byType(CodeView), findsOneWidget);
      await t.enterText(field(), 'b\n$long');
      await t.pumpAndSettle();
      expect(find.byType(CodeView), findsNothing);
      expect(state.file!.text, 'b\n$long');
      expect(t.takeException(), isNull);
    }, variant: onWindows);

    testWidgets('line numbers stay beside their lines, in both themes', (
      t,
    ) async {
      await show(t, 'a.dart', utf8.encode('int a = 1; // 😀\n' * 600));
      for (final dark in [true, false]) {
        await settings.set('dark', dark);
        await t.pumpAndSettle();
        expect(
          code(t).buildTextSpan(context: t.element(field())).toPlainText(),
          code(t).text,
        );
        final s = appTheme(dark ? Brightness.dark : Brightness.light)
            .colorScheme;
        final back = find.ancestor(
          of: find.byType(CodeGutter),
          matching: find.byType(ColoredBox),
        );
        expect(
          t.widget<ColoredBox>(back.first).color,
          dark ? s.surface : s.surfaceContainerLowest,
        );
      }
      // The same height for every line, also one with an emoji.
      final render = t.state<EditableTextState>(field()).renderEditable;
      final last = render.getLocalRectForCaret(
        TextPosition(offset: code(t).text.length),
      );
      expect(last.top / 600, closeTo(render.preferredLineHeight, .002));
      expect(CodeGutter.lineHeight, render.preferredLineHeight);

      // Clicks beside a line fold it.
      final c = code(t);
      await t.enterText(field(), 'void f() {\n  a();\n}\n');
      await t.pumpAndSettle();
      final gutter = t.getRect(find.byType(CodeGutter));
      await t.tapAt(Offset(gutter.right - 8, gutter.top + 16 + 9));
      await t.pumpAndSettle();
      expect(c.text, isNot(contains('a();')));
      // Copying takes the folded part along.
      final copied = <String>[];
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        },
      );
      t.state<EditableTextState>(field()).requestKeyboard();
      at(c, 0, c.text.length);
      await press(t, LogicalKeyboardKey.keyC);
      expect(copied.single, contains('a();'));
      await t.tapAt(Offset(gutter.right - 8, gutter.top + 16 + 9));
      await t.pumpAndSettle();
      expect(c.text, contains('a();'));
    }, variant: onWindows);

    testWidgets('a tab is as wide as four letters', (t) async {
      await show(t, 'a.cs', utf8.encode('\t\tint a;\n${'\t' * 60}x\nabcd'));
      final render = t.state<EditableTextState>(field()).renderEditable;
      double x(int at) =>
          render.getLocalRectForCaret(TextPosition(offset: at)).left;
      expect(x(2) - x(0), closeTo(8 * 13 * CodeText.letterWidth, 1));
      // No line is broken in two.
      final last = render.getLocalRectForCaret(
        TextPosition(offset: code(t).text.length),
      );
      expect(last.top / 2, closeTo(render.preferredLineHeight, .1));
    }, variant: onWindows);

    testWidgets('the right mouse button opens a menu', (t) async {
      await show(t, 'a.dart', utf8.encode('int a;\n'));
      await t.tapAt(
        t.getTopLeft(field()) + const Offset(20, 24),
        buttons: kSecondaryMouseButton,
        kind: PointerDeviceKind.mouse,
      );
      await t.pumpAndSettle();
      expect(find.text('Select all'), findsOneWidget);
    }, variant: onWindows);
  });
}
