import 'workspace.dart';

/// Commands that may run without asking when that is switched on. Left out on
/// purpose: ones that do not finish and start the program ("flutter run",
/// "dotnet watch"), ones that can send things out ("dotnet publish"), ones that
/// bring in new code from the internet, which the next build would then run
/// ("flutter pub add", "dotnet add package"), and ones that work on a database
/// or a phone ("dotnet ef", "adb install").
const defaultBuildCommands = [
  'flutter pub get',
  'flutter analyze',
  'flutter test',
  'flutter build',
  'flutter clean',
  'flutter doctor',
  'flutter --version',
  'dart pub get',
  'dart analyze',
  'dart format',
  'dart test',
  'dart --version',
  'dotnet restore',
  'dotnet build',
  'dotnet test',
  'dotnet clean',
  'dotnet format',
  'dotnet --info',
  'dotnet --version',
  'msbuild',
  ...buildCommandsSince2,
];

/// The default lines that came with the second version of the list.
const buildCommandsSince2 = [
  'flutter devices',
  'flutter gen-l10n',
  'flutter pub outdated',
  'adb devices',
  'git status',
  'git diff',
  'git log',
];

/// What may follow "git status", "git diff" and "git log". These have options
/// that write files or start other programs, and git also takes shortened
/// names of options, so only known ones pass.
final _gitOption = RegExp(r'^(--?|-[spbuvwpM]|-\d+|-n\d*|-U\d+|-u(no|all|normal)|'
    r'--(short|branch|porcelain(=v?\d)?|long|untracked-files(=\w+)?|ignored|'
    r'staged|cached|stat|shortstat|numstat|summary|name-only|name-status|'
    r'compact-summary|check|patch|word-diff|minimal|patience|histogram|'
    r'ignore-all-space|ignore-space-change|oneline|graph|decorate|all|reverse|'
    r'merges|no-merges|first-parent|follow|no-color|no-pager|max-count=\d+|'
    r'(since|until|after|before|author|grep)=.*))$');

const _interpreters = {
  'powershell', 'pwsh', 'cmd', 'bash', 'sh', 'wsl', 'python', 'python3', 'py',
  'node',
};

/// Characters that a shell gives a meaning, or that hide what will run.
final _special = RegExp(r'[;|&<>`$(){}@%^*?\[\]]');

/// Line breaks, and other characters that cannot be seen.
final _hidden = RegExp('[\\x00-\\x1f\\x7f-\\xa0\\u2000-\\u200f'
    '\\u2028-\\u202f\\u205f-\\u206f\\u3000\\ufeff]');

/// PowerShell treats these like straight quotes.
final _curly = RegExp('[\\u2018-\\u201f]');
final _program = RegExp(r'^\w[\w.+-]*$');

/// Says what is wrong with a line of the list, or returns null.
String? checkBuildLine(String line) {
  line = line.trim();
  if (line.isEmpty) return null;
  final exact = _exact(line);
  if (exact != null) {
    return exact.isEmpty || _hidden.hasMatch(exact)
        ? '"$line" needs a command on one line after the =.'
        : null;
  }
  final words = _split(line);
  if (words == null) {
    return '"$line" has characters that are not allowed here.';
  }
  if (!_program.hasMatch(words.first)) {
    return '"$line" must start with the name of a program, not a path.';
  }
  final name =
      words.first.toLowerCase().replaceFirst(RegExp(r'\.(exe|cmd|bat)$'), '');
  if (_interpreters.contains(name) &&
      words.skip(1).every((w) => w.startsWith(RegExp('[-/]')))) {
    return '"$line" would allow any command.';
  }
  return null;
}

/// Whether [command] is one of the [allowed] ones, with nothing added that
/// could do more than that or reach outside the open folder. When in doubt it
/// says no, and the user is asked. [bash] is for shells where a backslash
/// changes the next character.
///
/// [folder] is where it would run, if that is not the open folder.
bool isBuildCommand(String command, List<String> allowed, Workspace workspace,
    {required bool bash, String? folder}) {
  command = command.trim();
  if (allowed.any((line) => _isExactly(line, command))) return true;
  if (bash && command.contains(r'\')) return false;
  final words = _split(command);
  if (words == null || !_program.hasMatch(words.first)) return false;
  List<String>? listed;
  for (final line in allowed) {
    if (line.trim().isEmpty || _exact(line) != null || checkBuildLine(line) != null) continue;
    final want = _split(line.trim())!;
    if (want.length > words.length) continue;
    final same = want.indexed
        .every((w) => w.$2.toLowerCase() == words[w.$1].toLowerCase());
    // The longest one says most about what the user meant.
    if (same && want.length > (listed?.length ?? 0)) listed = want;
  }
  if (listed == null) return false;
  final program = words.first.toLowerCase();
  if (program == 'git' &&
      const {'status', 'diff', 'log'}.contains(words.elementAtOrNull(1)?.toLowerCase()) &&
      words
          .skip(listed.length)
          .any((w) => w.startsWith('-') && !_gitOption.hasMatch(w))) {
    return false;
  }
  final switches = program == 'msbuild' || program == 'dotnet';
  return words
      .skip(1)
      .every((w) => _staysInside(w, workspace, folder, switches));
}

/// The command in a line that starts with "=", which allows only that text.
String? _exact(String line) {
  line = line.trim();
  return line.startsWith('=') ? line.substring(1).trim() : null;
}

bool _isExactly(String line, String command) =>
    command.isNotEmpty &&
    _exact(line) == command &&
    checkBuildLine(line) == null;

/// The line that would let [command] run without asking, or null if it is
/// covered already or cannot be put on the list.
String? buildLineFor(String command, List<String> allowed, Workspace workspace,
    {required bool bash, String? folder}) {
  command = command.trim();
  if (command.isEmpty ||
      command.length > 1000 ||
      _hidden.hasMatch(command) ||
      isBuildCommand(command, allowed, workspace, bash: bash, folder: folder)) {
    return null;
  }
  return isBuildCommand(command, [command], workspace,
          bash: bash, folder: folder)
      ? command
      : '= $command';
}

/// Splits a command into words, or returns null if a shell could read it in
/// any other way.
List<String>? _split(String s) {
  if (s.isEmpty || _special.hasMatch(s)) return null;
  if (_hidden.hasMatch(s) || _curly.hasMatch(s)) return null;
  final words = <String>[];
  var i = 0;
  while (i < s.length) {
    if (s[i] == ' ') {
      i++;
      continue;
    }
    final word = StringBuffer();
    while (i < s.length && s[i] != ' ') {
      final c = s[i];
      if (c != '"' && c != "'") {
        word.write(c);
        i++;
        continue;
      }
      // A quoted part must begin a word, or a value, and must end the word.
      final before = word.toString();
      if (words.isEmpty || !(before.isEmpty || before.endsWith('=') || before.endsWith(':'))) {
        return null;
      }
      final end = s.indexOf(c, i + 1);
      if (end < 0 || (end + 1 < s.length && s[end + 1] != ' ')) return null;
      final inside = s.substring(i + 1, end);
      // Windows programs would read these two differently from the shell.
      if (inside.contains('"') || inside.endsWith(r'\')) return null;
      word.write(inside);
      i = end + 1;
    }
    words.add(word.toString());
  }
  return words;
}

/// MSBuild's options can start with a slash, like a path.
final _slashOption = RegExp(
    r'^/(property|p|target|t|maxcpucount|m|verbosity|v|nologo|restore|'
    r'nodereuse|nr|consoleloggerparameters|clp|fileloggerparameters|flp|'
    r'binarylogger|bl)(:|$)',
    caseSensitive: false);

bool _staysInside(
    String word, Workspace workspace, String? folder, bool slashOptions) {
  if (word.contains('..') || word.contains('~')) return false;
  final option = slashOptions ? _slashOption.firstMatch(word) : null;
  return _valueInside(
      option == null ? word : word.substring(option.end), workspace, folder);
}

/// Checks the text itself, and each value after "=", ":", or "," in it.
bool _valueInside(String v, Workspace workspace, String? folder) {
  if (v.isEmpty) return true;
  if (v.startsWith('/') || v.startsWith(r'\')) return false;
  var path = v;
  String? rest;
  if (RegExp('^[A-Za-z]:').hasMatch(v)) {
    // A full path. "C:x" means a place that cannot be known here.
    if (!RegExp(r'^[A-Za-z]:[\\/][^:=,]*$').hasMatch(v)) return false;
  } else {
    final at = v.indexOf(RegExp('[=:,]'));
    if (at >= 0) {
      path = v.substring(0, at);
      rest = v.substring(at + 1);
    }
  }
  try {
    workspace.resolve(path, from: folder);
  } on Exception {
    return false;
  }
  return rest == null || _valueInside(rest, workspace, folder);
}
