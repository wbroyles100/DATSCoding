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

/// The open folder, and any that were added to it. Every path from the model
/// passes through [resolve], which refuses anything that ends up outside them.
///
/// Paths in an added folder start with its name and a colon, as in
/// "api:/lib/x.cs". Windows allows no colon in names, so nothing in the open
/// folder can have such a path.
class Workspace {
  Workspace(String folder)
      : root = p.normalize(Directory(folder).absolute.resolveSymbolicLinksSync());

  final String root;
  String get name => p.basename(root).isEmpty ? root : p.basename(root);

  /// The added folders: where each one is, by name.
  Map<String, String> get added => Map.unmodifiable(_added);
  final Map<String, String> _added = {};
  List<String> get roots => [root, ..._added.values];

  /// Adds a folder to the project and returns its name. [home] is the user's
  /// own folder.
  String add(String folder, {String? home}) {
    final String real;
    try {
      real = p.normalize(Directory(folder).absolute.resolveSymbolicLinksSync());
      Directory(real).listSync();
    } on FileSystemException {
      throw ToolError('Cannot open $folder.');
    }
    final env = Platform.environment;
    home ??= env[Platform.isWindows ? 'USERPROFILE' : 'HOME'];
    final windows = env['SystemRoot'];
    bool within(String outer, String inner) =>
        p.equals(outer, inner) || p.isWithin(outer, inner);
    if (p.equals(real, p.dirname(real)) ||
        (home != null && within(real, home)) ||
        (windows != null && within(windows, real))) {
      throw ToolError('$real holds much more than a project. Choose the '
          'folder of the project itself.');
    }
    for (final r in roots) {
      if (within(r, real)) {
        throw ToolError('$real is in this project already.');
      }
      if (within(real, r)) {
        throw ToolError('$real contains $r, which is in this project. Open '
            'the outer folder instead.');
      }
    }
    // At least two letters, because one would look like a drive.
    var base = p.basename(real).replaceAll(RegExp(r'[\s:"<>|]+'), '-');
    if (base.length < 2) base = 'folder-$base';
    var name = base;
    for (var i = 2;
        [this.name, ..._added.keys]
            .any((n) => n.toLowerCase() == name.toLowerCase());
        i++) {
      name = '$base-$i';
    }
    _added[name] = real;
    return name;
  }

  void remove(String name) => _added.remove(name);

  /// Which of the folders [full] is in, or null.
  String? rootOf(String full) => roots
      .where((r) => p.equals(r, full) || p.isWithin(r, full))
      .firstOrNull;

  static const maxTextBytes = 2 * 1024 * 1024;

  /// Folders that are large, generated, or not useful to read.
  static const skippedDirs = {
    '.git', '.hg', '.svn', 'node_modules', '.dart_tool', 'build', 'dist',
    'bin', 'obj', 'target', '.gradle', '.idea', '.vs', '__pycache__', '.venv',
    'venv', '.mypy_cache', '.pytest_cache', '.next', 'Library', 'Temp',
  };

  static final _inAdded = RegExp(r'^([^\\/:]{2,}):[\\/]*(.*)$');

  /// The full path. A relative one starts in [from], which is the open folder
  /// if it is not given.
  String resolve(String path, {bool forWrite = false, String? from}) {
    var input = path.trim();
    if (input.isEmpty) input = '.';
    if (!Platform.isWindows) input = input.replaceAll('\\', '/');
    var base = from ?? root;
    if (_inAdded.firstMatch(input) case final m?) {
      final name = m[1]!.toLowerCase();
      final at = _added.keys.where((n) => n.toLowerCase() == name).firstOrNull;
      if (at != null) {
        base = _added[at]!;
        input = m[2]!.isEmpty ? '.' : m[2]!;
      }
    }
    final full = p.normalize(p.isAbsolute(input) ? input : p.join(base, input));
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
      for (final part in p.split(p.relative(target, from: rootOf(target)))) {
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
    if (rootOf(full) == null) {
      throw ToolError(_added.isEmpty
          ? '"$shown" is outside the open folder.'
          : '"$shown" is outside the folders of this project.');
    }
  }

  /// The short path of something in the project, which [resolve] understands.
  String relative(String full) {
    for (final MapEntry(key: name, value: at) in _added.entries) {
      if (p.equals(at, full)) return '$name:/';
      if (p.isWithin(at, full)) {
        return '$name:/${p.relative(full, from: at).replaceAll('\\', '/')}';
      }
    }
    return p.relative(full, from: root).replaceAll('\\', '/');
  }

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

  static final _badName = RegExp(r'[<>:"/\\|?*\x00-\x1f]');

  /// Names that mean a device in Windows, also with an ending.
  static final _device = RegExp(
      r'^(con|prn|aux|nul|conin\$|conout\$|(com|lpt)[0-9\u00b9\u00b2\u00b3])'
      r' *(\..*)?$',
      caseSensitive: false);

  /// Says why something cannot have this name, or returns null.
  static String? nameProblem(String name) {
    if (name.trim().isEmpty) return 'Enter a name.';
    if (_badName.hasMatch(name)) {
      return r'A name cannot have any of these: \ / : * ? " < > |';
    }
    if (name.endsWith('.') || name.endsWith(' ')) {
      return 'A name cannot end with a dot or a space.';
    }
    if (_device.hasMatch(name)) {
      return 'Windows keeps the name "$name" for itself.';
    }
    return name.length > 255 ? 'This name is too long.' : null;
  }

  /// Makes one folder called [name] in the folder [parent], and returns its
  /// full path. Never touches what is there.
  String newFolder(String parent, String name) {
    if (nameProblem(name) case final problem?) throw ToolError(problem);
    if (name.toLowerCase() == '.git') {
      throw ToolError('A folder called .git cannot be made here.');
    }
    if (!Directory(parent).existsSync()) {
      throw ToolError('"${p.basename(parent)}" is not there any more.');
    }
    final full = resolve(p.join(parent, name), forWrite: true);
    if (FileSystemEntity.typeSync(full, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw ToolError('There is already something called "$name".');
    }
    try {
      Directory(full).createSync();
    } on FileSystemException catch (e) {
      throw ToolError('The folder could not be made: '
          '${e.osError?.message ?? e.message}');
    }
    return full;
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
    final pending = <FileSystemEntity>[
      for (final start in path == null ? roots.reversed : [resolve(path)])
        if (File(start).existsSync()) File(start) else Directory(start),
    ];
    while (pending.isNotEmpty && hits.length < 100) {
      final e = pending.removeLast();
      if (e is Directory) {
        pending.addAll(children(e.path)
            // Old chats would fill the answer, unless one is asked for.
            .where((c) => c is Directory
                ? !isSkipped(p.basename(c.path))
                : !c.path.toLowerCase().endsWith('.chat'))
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
