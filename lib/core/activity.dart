import 'dart:convert';

import 'background.dart' show withoutCodes;
import 'chat.dart';
import 'db/db_tools.dart';

/// What a chat is doing while it works, from what really happens in it. The
/// window looks at it a few times a second. It is never saved.
class Activity {
  /// Replaced in tests.
  static DateTime Function() clock = DateTime.now;

  /// After this long without a sign of life, the line says so.
  static const quietAfter = Duration(seconds: 30);

  DateTime? _since, _news;
  String doing = '';

  /// How much of it there is so far, such as "210 lines".
  String amount = '';

  /// The last line that a command wrote.
  String detail = '';

  /// What is known for certain when nothing new comes, such as "still
  /// connected". Empty if nothing is.
  String alive = '';

  void begin(String doing) {
    _since = clock();
    now(doing);
  }

  void now(String doing, {String amount = '', String alive = ''}) {
    if (_since == null) return;
    if (doing != this.doing) detail = '';
    this
      ..doing = doing
      ..amount = amount
      ..alive = alive;
    _news = clock();
  }

  /// Something came, whatever it was.
  void seen() => _news = clock();

  void output(String text) {
    seen();
    final line = withoutCodes(text)
        .split('\n')
        .map((l) => l.trim())
        .lastWhere((l) => l.isNotEmpty, orElse: () => '');
    if (line.isEmpty) return;
    detail = line.length > 200 ? line.substring(0, 200) : line;
  }

  void end() {
    _since = _news = null;
    doing = amount = detail = alive = '';
  }

  /// Since the message was sent.
  String get time => _clockText(_since);

  /// Not empty when nothing has come for a while.
  String get quiet {
    final news = _news;
    if (news == null || clock().difference(news) < quietAfter) return '';
    return 'No news for ${_clockText(news)}${alive.isEmpty ? '' : ', $alive'}';
  }

  static String _clockText(DateTime? from) {
    if (from == null) return '';
    final d = clock().difference(from);
    String two(int n) => '$n'.padLeft(2, '0');
    return d.inHours > 0
        ? '${d.inHours}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}'
        : '${d.inMinutes}:${two(d.inSeconds % 60)}';
  }
}

/// What the card of a step says.
String toolTitle(ToolItem i) {
  if (i.title != null) return i.title!;
  final path = i.args['path'] ?? '.';
  return switch (i.name) {
    'list_files' => 'List $path',
    'read_file' => 'Read $path',
    'search_text' => 'Search for "${i.args['query']}"',
    'edit_file' => 'Edit $path',
    'write_file' => i.change != null && i.change!.before == null
        ? 'Create $path'
        : 'Write $path',
    'run_command' => 'Run ${i.args['command']}',
    'list_databases' => 'List databases',
    'describe_database' => 'Look at ${i.args['table'] ?? 'the tables'} in '
        '${i.args['connection'] ?? 'the database'}',
    'query_database' => queryTitle(i.args['connection'], '${i.args['sql']}'),
    _ => i.name,
  };
}

const _ing = {
  'List': 'Listing', 'Read': 'Reading', 'Search': 'Searching', //
  'Edit': 'Editing', 'Create': 'Creating', 'Write': 'Writing',
  'Run': 'Running', 'Start': 'Starting', 'Stop': 'Stopping',
  'Send': 'Sending', 'Look': 'Looking', 'Find': 'Finding', 'Open': 'Opening',
};

/// The same for a step that is going on: "Run x" becomes "Running x".
String toolDoing(ToolItem i) {
  final title = toolTitle(i).trim().split('\n').first;
  final space = title.indexOf(' ');
  final verb = space < 0 ? null : _ing[title.substring(0, space)];
  if (verb != null) return '$verb${title.substring(space)}';
  return title.startsWith('Helper: ') ? title : 'Working on: $title';
}

final _pathKey =
    RegExp(r'"(?:path|file_path|notebook_path)"\s*:\s*("(?:[^"\\]|\\.)*")');
final _textKey =
    RegExp(r'"(?:content|new_text|new_string|new_source)"\s*:\s*"');

/// What the model is writing, from the part of a tool's arguments that is
/// there: the file, and how many lines of it.
(String doing, String amount) writing(
    String tool, String args, String Function(String path) short) {
  if (!const {
    'write_file', 'edit_file', 'Write', 'Edit', 'NotebookEdit', //
  }.contains(tool)) {
    return ('Preparing the next step', '');
  }
  String? path;
  if (_pathKey.firstMatch(args)?[1] case final quoted?) {
    try {
      path = short(jsonDecode(quoted) as String);
    } on FormatException {
      path = null;
    }
  }
  var lines = 0;
  if (_textKey.firstMatch(args) case final start?) {
    lines = 1;
    for (var i = start.end; i < args.length && args[i] != '"'; i++) {
      if (args[i] != r'\') continue;
      if (++i < args.length && args[i] == 'n') lines++;
    }
  }
  return (
    'Writing ${path ?? 'a file'}',
    lines == 0 ? '' : '$lines line${lines == 1 ? '' : 's'}',
  );
}
