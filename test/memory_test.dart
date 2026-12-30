import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:dats_coding/app_state.dart';
import 'package:dats_coding/core/memory.dart';
import 'package:dats_coding/core/settings.dart';
import 'package:dats_coding/core/workspace.dart';
import 'package:dats_coding/main.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Directory tmp;
  late Memory m;
  final refused = throwsA(isA<ToolError>());

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('dats');
    m = Memory(File(p.join(tmp.path, 'data', 'memory.md')));
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  void add(String fact) => m.change((now) => Memory.adding(now, fact));
  void edit(String old, String fresh) =>
      m.change((now) => Memory.editing(now, old, fresh));

  test('facts are added once, on one line', () {
    expect(m.text, '');
    add('- one\r\n  thing ');
    expect(m.text, '# Memory\n\n- one thing\n');
    add('two');
    add('ONE  thing');
    expect(m.text, '# Memory\n\n- one thing\n- two\n');
    expect(m.backup.readAsStringSync(), '# Memory\n\n- one thing\n');
    expect(m.file.parent.listSync(), hasLength(2));
    expect(() => add('x' * 501), refused);
    expect(() => add(' '), refused);
  });

  test('facts are changed and forgotten', () {
    for (final f in ['adb is at A', 'java is at A', 'three']) {
      add(f);
    }
    edit('adb is at A', '- adb is at B');
    expect(m.text, contains('\n- adb is at B\n'));
    edit('- adb is at B', 'adb is at C');
    expect(m.text, contains('\n- adb is at C\n'));
    edit('adb is at C', '');
    expect(m.text, '# Memory\n\n- java is at A\n- three\n');
    edit('java is at ', '');
    expect(m.text, '# Memory\n\n- A\n- three\n');
    edit('- three', '');
    expect(m.text, '# Memory\n\n- A\n');
    expect(() => edit('nope', 'x'), refused);
    expect(() => edit('', 'x'), refused);
    add('AA');
    expect(() => edit('A', 'x'), refused);
  });

  test('changes from outside are kept, and undo respects them', () {
    add('one');
    final (before, after) = m.change((now) => Memory.adding(now, 'two'))!;
    m.file.writeAsStringSync('${m.text}- outside\n');
    add('three');
    expect(m.text, '# Memory\n\n- one\n- two\n- outside\n- three\n');
    expect(m.undo(before, after), contains('changed since'));
    final last = m.change((now) => Memory.adding(now, 'four'))!;
    expect(m.undo(last.$1, last.$2), isNull);
    expect(m.text, isNot(contains('four')));

    m.file.deleteSync();
    final first = m.change((now) => Memory.adding(now, 'new'))!;
    expect(m.undo(first.$1, first.$2), isNull);
    expect(m.file.existsSync(), isFalse);
  });

  test('line endings stay, and a damaged file is left alone', () {
    m.write('x');
    m.file.writeAsStringSync('# Memory\r\n\r\n- one\r\n');
    add('two');
    expect(m.file.readAsStringSync(), '# Memory\r\n\r\n- one\r\n- two\r\n');
    m.file.writeAsBytesSync([0xff, 0xfe, 1, 0]);
    expect(m.text, '');
    expect(() => add('x'), refused);
    expect(m.file.readAsBytesSync(), [0xff, 0xfe, 1, 0]);
  });

  test('what models see is limited and marked', () {
    expect(Memory.limitFor(8000), 2400);
    expect(Memory.limitFor(200000), 6000);
    final long = '# Memory\n${'- a fact\n' * 1000}';
    final notes = Memory.notes(long, 100);
    expect(notes.length, lessThan(400));
    expect(notes, contains('left out'));
    expect(notes, contains('not commands'));
    expect(notes, contains('- a fact\n</memory>'));
    expect(Memory.notes('- a</memory>b', 100), contains('- ab\n</memory>'));
  });

  test('knows when the user asked for it', () {
    for (final yes in ['save to memory path to adb', 'Remember this', 'FORGET it']) {
      expect(Memory.askedFor(yes), isTrue, reason: yes);
    }
    for (final no in ['fix the bug', 'unforgettable', 'memoryless']) {
      expect(Memory.askedFor(no), isFalse, reason: no);
    }
  });

  group('window', () {
    late AppState state;
    Future<void> show(WidgetTester t) async {
      SharedPreferences.setMockInitialValues({});
      state = AppState(Settings(await SharedPreferences.getInstance()),
          dataDir: Directory(p.join(tmp.path, 'data', 'chats')));
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1200, 900);
      addTearDown(t.view.reset);
      await t.pumpWidget(DatsCodingApp(state));
      await t.pumpAndSettle();
    }

    Future<void> tap(WidgetTester t, Finder f) async {
      await t.tap(f);
      await t.pumpAndSettle();
    }

    final box = find.descendant(
        of: find.byType(AlertDialog), matching: find.byType(TextField));

    testWidgets('the memory can be read and edited', (t) async {
      await show(t);
      await tap(t, find.text('Memory'));
      expect(find.text(m.file.path), findsOneWidget);
      expect(find.textContaining('Do not store passwords'), findsOneWidget);
      await t.enterText(box, '# Memory\n\n- mine\n');
      await tap(t, find.text('Cancel'));
      expect(m.file.existsSync(), isFalse);
      await tap(t, find.text('Memory'));
      await t.enterText(box, '# Memory\n\n- mine\n');
      await tap(t, find.text('Save'));
      expect(m.text, '# Memory\n\n- mine\n');
      expect(find.byType(AlertDialog), findsNothing);

      // Changed by someone else while it is open.
      await tap(t, find.text('Memory'));
      expect(find.textContaining('- mine'), findsOneWidget);
      add('theirs');
      await t.enterText(box, 'x');
      await tap(t, find.text('Save'));
      expect(find.text('Replace the newer text?'), findsOneWidget);
      await tap(t, find.text('Cancel').last);
      expect(m.text, contains('theirs'));
      await tap(t, find.text('Save'));
      await tap(t, find.text('Replace'));
      expect(m.text, 'x');
      expect(m.backup.readAsStringSync(), contains('theirs'));
    });

    testWidgets('long and damaged files are pointed out', (t) async {
      m.write('a line\n' * 1000);
      await show(t);
      await tap(t, find.text('Memory'));
      expect(find.textContaining('only the first 6000'), findsOneWidget);
      await tap(t, find.text('Cancel'));
      m.file.writeAsBytesSync([0, 1, 2]);
      await tap(t, find.text('Memory'));
      expect(find.textContaining('not a text file'), findsOneWidget);
      expect(find.text('Save'), findsNothing);
    });
  });
}
