import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'workspace.dart';

/// Asks git something that changes nothing. Null when there is no git, or it
/// does not want to say.
Future<int?> _git(String folder, List<String> args) async {
  try {
    final r = await Process.run(
        'git', ['-c', 'core.fsmonitor=false', ...args],
        workingDirectory: folder,
        environment: {'GIT_OPTIONAL_LOCKS': '0'}).timeout(
        const Duration(seconds: 10));
    return r.exitCode;
  } on Exception {
    return null;
  }
}

/// Sees to it that git leaves the saved chat [full] out, with a line in the
/// .gitignore of its project folder. Returns what the user should know, if
/// anything.
Future<String?> keepOutOfGit(Workspace ws, String full) async {
  final root = ws.rootOf(full)!;
  final path = p.relative(full, from: root).replaceAll('\\', '/');
  // 0 is yes, 1 is no; anything else means that git cannot tell.
  Future<int?> ignored() =>
      _git(root, ['check-ignore', '-q', '--no-index', '--', path]);
  if (await _git(root, ['ls-files', '--error-unmatch', '--', path]) == 0) {
    return 'Careful: git already has this file, so its changes still go along '
        'when you commit.';
  }
  final said = await ignored();
  if (said == 0) return null;
  try {
    final added = _addLine(File(ws.resolve(p.join(root, '.gitignore'), forWrite: true)));
    if (said == 1 && await ignored() != 0) {
      return 'Careful: another rule makes git take this file along.';
    }
    return added
        ? 'Git leaves saved chats out: "*.chat" was added to .gitignore.'
        : null;
  } on ToolError catch (e) {
    return 'Careful: git may take this file along. ${e.message}';
  } on FileSystemException {
    return 'Careful: git may take this file along, because .gitignore could '
        'not be changed.';
  }
}

/// Returns whether the line was missing. What is there stays byte for byte.
bool _addLine(File f) {
  if (!f.existsSync()) {
    f.writeAsStringSync('*.chat\n', flush: true);
    return true;
  }
  final bytes = f.readAsBytesSync();
  if (bytes.length >= 2 &&
      (bytes[0] == 0xff && bytes[1] == 0xfe ||
          bytes[0] == 0xfe && bytes[1] == 0xff)) {
    throw ToolError('.gitignore is in UTF-16, which git cannot read.');
  }
  final text = latin1.decode(bytes);
  final lines = text.split(RegExp('\r?\n')).map((l) => l.trimRight()).toList();
  final at = lines.lastIndexOf('*.chat');
  if (at >= 0 && !lines.skip(at).any((l) => l.startsWith('!') && l.contains('chat'))) {
    return false;
  }
  final end = text.contains('\r\n') ? '\r\n' : '\n';
  final whole = text.isEmpty || text.endsWith('\n');
  f.writeAsStringSync(whole ? '*.chat$end' : '$end*.chat',
      mode: FileMode.append, flush: true);
  return true;
}
