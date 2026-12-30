import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// A problem the model (or the user) can act on.
class ToolError implements Exception {
  ToolError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Text read from disk, with what is needed to write it back unchanged.
class TextFile {
  TextFile(this.text, {this.crlf = false, this.bom = false});

  /// Always uses \n line endings.
  final String text;
  final bool crlf;
  final bool bom;
}

/// The open folder. Every path from the model passes through [resolve], which
/// refuses anything that ends up outside the folder.
class Workspace {
  Workspace(String folder)
      : root = p.normalize(Directory(folder).absolute.resolveSymbolicLinksSync());

  final String root;
  String get name => p.basename(root).isEmpty ? root : p.basename(root);

  static const maxTextBytes = 2 * 1024 * 1024;

  /// Folders that are large, generated, or not useful to read.
  static const skippedDirs = {
    '.git', '.hg', '.svn', 'node_modules', '.dart_tool', 'build', 'dist',
    'bin', 'obj', 'target', '.gradle', '.idea', '.vs', '__pycache__', '.venv',
    'venv', '.mypy_cache', '.pytest_cache', '.next', 'Library', 'Temp',
  };

  String resolve(String path, {bool forWrite = false}) {
    var input = path.trim();
    if (input.isEmpty) input = '.';
    if (!Platform.isWindows) input = input.replaceAll('\\', '/');
    final full = p.normalize(p.isAbsolute(input) ? input : p.join(root, input));
    _requireInside(full, path);
    // Follow links on the part that exists, so a link cannot lead outside.
    var existing = full;
    while (FileSystemEntity.typeSync(existing, followLinks: false) ==
            FileSystemEntityType.notFound &&
        !p.equals(existing, p.dirname(existing))) {
      existing = p.dirname(existing);
    }
    final String real;
    try {
      real = File(existing).resolveSymbolicLinksSync();
    } on FileSystemException {
      throw ToolError('Cannot open "$path".');
    }
    _requireInside(real, path);
    if (forWrite) {
      final target = p.join(real, p.relative(full, from: existing));
      for (final part in p.split(p.relative(target, from: root))) {
        if (part == '.') continue;
        // Names Windows would silently turn into a different file.
        if (Platform.isWindows &&
            (part.contains(':') || part.endsWith('.') || part.endsWith(' '))) {
          throw ToolError('"$path" is not a valid file name.');
        }
        if (part.toLowerCase() == '.git' ||
            (Platform.isWindows && part.toLowerCase().startsWith('git~'))) {
          throw ToolError('Files inside .git cannot be changed.');
        }
      }
    }
    return full;
  }

  void _requireInside(String full, String shown) {
    if (!p.equals(full, root) && !p.isWithin(root, full)) {
      throw ToolError('"$shown" is outside the open folder.');
    }
  }

  String relative(String full) =>
      p.relative(full, from: root).replaceAll('\\', '/');

  static bool isSkipped(String name) => skippedDirs.contains(name);

  /// Direct children: folders first, then files, by name. Links are left out.
  List<FileSystemEntity> children(String dir) {
    final List<FileSystemEntity> items;
    try {
      items = Directory(dir).listSync(followLinks: false);
    } on FileSystemException {
      return [];
    }
    return items.where((e) => e is Directory || e is File).toList()
      ..sort((a, b) {
        if ((a is Directory) != (b is Directory)) return a is Directory ? -1 : 1;
        return p
            .basename(a.path)
            .toLowerCase()
            .compareTo(p.basename(b.path).toLowerCase());
      });
  }

  String listFiles(String path, int depth) {
    final dir = resolve(path);
    if (!Directory(dir).existsSync()) throw ToolError('No folder at "$path".');
    final out = <String>[];
    var full = false;
    void walk(String d, int level) {
      for (final e in children(d)) {
        if (out.length >= 400) {
          full = true;
          return;
        }
        final isDir = e is Directory;
        final skipped = isDir && isSkipped(p.basename(e.path));
        out.add('${relative(e.path)}${isDir ? '/' : ''}'
            '${skipped ? ' (contents not listed)' : ''}');
        if (isDir && !skipped && level < depth) walk(e.path, level + 1);
      }
    }

    walk(dir, 1);
    if (out.isEmpty) return 'The folder is empty.';
    if (full) out.add('... more entries not shown. List a subfolder instead.');
    return out.join('\n');
  }

  static TextFile decode(List<int> bytes, String shown) {
    final bom = bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF;
    if (bytes.contains(0)) throw ToolError('"$shown" is not a text file.');
    final String raw;
    try {
      raw = utf8.decode(bom ? bytes.sublist(3) : bytes);
    } on FormatException {
      throw ToolError('"$shown" is not UTF-8 text, so it cannot be opened.');
    }
    return TextFile(raw.replaceAll('\r\n', '\n'),
        crlf: raw.contains('\r\n'), bom: bom);
  }

  TextFile readText(String path) {
    final file = File(resolve(path));
    if (!file.existsSync()) throw ToolError('No file at "$path".');
    if (file.lengthSync() > maxTextBytes) {
      throw ToolError('"$path" is larger than 2 MB, so it cannot be opened.');
    }
    return decode(file.readAsBytesSync(), path);
  }

  /// Null when the file does not exist.
  TextFile? readIfExists(String path) =>
      File(resolve(path)).existsSync() ? readText(path) : null;

  void writeText(String path, String text, {TextFile? like}) {
    final file = File(resolve(path, forWrite: true));
    if (Directory(file.path).existsSync()) {
      throw ToolError('"$path" is a folder.');
    }
    file.parent.createSync(recursive: true);
    var body = text.replaceAll('\r\n', '\n');
    if (like?.crlf ?? false) body = body.replaceAll('\n', '\r\n');
    file.writeAsBytesSync([
      if (like?.bom ?? false) ...[0xEF, 0xBB, 0xBF],
      ...utf8.encode(body),
    ], flush: true);
  }

  String readNumbered(String path, int? from, int? to) {
    final lines = readText(path).text.split('\n');
    final start = (from ?? 1).clamp(1, lines.length);
    final wanted = (to ?? start + 399).clamp(start, lines.length);
    final out = StringBuffer();
    var line = start;
    for (; line <= wanted && out.length < 24000; line++) {
      final t = lines[line - 1];
      out.writeln('$line\t${t.length > 1000 ? '${t.substring(0, 1000)}…' : t}');
    }
    if (line <= lines.length) {
      out.writeln('[Lines $start-${line - 1} of ${lines.length}. '
          'Use start_line to read more.]');
    }
    return out.toString();
  }

  Future<String> search(String query, {bool regex = false, String? path}) async {
    if (query.isEmpty) throw ToolError('The search text is empty.');
    final RegExp re;
    try {
      re = RegExp(regex ? query : RegExp.escape(query), caseSensitive: false);
    } on FormatException catch (e) {
      throw ToolError('That is not a valid regular expression: ${e.message}');
    }
    final hits = <String>[];
    final start = resolve(path ?? '.');
    final pending = <FileSystemEntity>[
      if (File(start).existsSync()) File(start) else Directory(start),
    ];
    while (pending.isNotEmpty && hits.length < 100) {
      final e = pending.removeLast();
      if (e is Directory) {
        pending.addAll(children(e.path)
            .where((c) => c is! Directory || !isSkipped(p.basename(c.path)))
            .toList()
            .reversed);
        continue;
      }
      if (e is! File) continue;
      try {
        if (await e.length() > maxTextBytes) continue;
        final text = decode(await e.readAsBytes(), e.path).text;
        for (final (i, line) in text.split('\n').indexed) {
          if (!re.hasMatch(line)) continue;
          final t = line.trim();
          hits.add('${relative(e.path)}:${i + 1}: '
              '${t.length > 200 ? '${t.substring(0, 200)}…' : t}');
          if (hits.length >= 100) break;
        }
      } on ToolError {
        continue; // Binary or not UTF-8.
      } on FileSystemException {
        continue;
      }
    }
    if (hits.isEmpty) return 'No matches.';
    if (hits.length >= 100) hits.add('[Stopped at 100 matches.]');
    return hits.join('\n');
  }
}
