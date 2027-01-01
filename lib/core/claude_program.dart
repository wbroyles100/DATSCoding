import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Where the user's own Claude Code is, and how to start it. The app never
/// signs in, reads credentials, or talks to Anthropic itself.
class ClaudeProgram {
  const ClaudeProgram(this.exe, [this.prefix = const []]);
  final String exe;

  /// Arguments that go before Claude Code's own.
  final List<String> prefix;

  static final _windows = Platform.isWindows;

  /// Looks in the usual places, every time, because updates move the program.
  /// Returns null when there is none.
  static ClaudeProgram? find(
      {String chosen = '', Map<String, String>? environment}) {
    final env = environment ?? Platform.environment;
    if (chosen.trim().isNotEmpty) {
      final path = chosen.trim().replaceAll('"', '');
      // Only the program itself: a script would need a shell.
      final ok = File(path).existsSync() &&
          (!_windows || p.extension(path).toLowerCase() == '.exe');
      return ok ? ClaudeProgram(path) : null;
    }
    final name = _windows ? 'claude.exe' : 'claude';
    final home = env[_windows ? 'USERPROFILE' : 'HOME'] ?? '';
    final path = [
      for (final d in (env['PATH'] ?? env['Path'] ?? '').split(_windows ? ';' : ':'))
        if (p.isAbsolute(d.replaceAll('"', ''))) d.replaceAll('"', ''),
    ];
    for (final d in [
      ...path,
      if (home.isNotEmpty) p.join(home, '.local', 'bin'),
    ]) {
      final f = p.join(d, name);
      if (File(f).existsSync()) return ClaudeProgram(f);
    }
    for (final d in [
      ...path,
      if (env['APPDATA'] != null) p.join(env['APPDATA']!, 'npm'),
    ]) {
      final found = _npm(d, path);
      if (found != null) return found;
    }
    return home.isEmpty ? null : _editorExtension(home, name);
  }

  /// npm puts a script in [dir]; this returns the program behind it.
  static ClaudeProgram? _npm(String dir, List<String> path) {
    if (!File(p.join(dir, 'claude.cmd')).existsSync()) return null;
    final package =
        p.join(dir, 'node_modules', '@anthropic-ai', 'claude-code');
    final exe = p.join(package, 'bin', 'claude.exe');
    if (File(exe).existsSync()) return ClaudeProgram(exe);
    final script = p.join(package, 'cli.js');
    if (!File(script).existsSync()) return null;
    for (final d in [dir, ...path]) {
      final node = p.join(d, 'node.exe');
      if (File(node).existsSync()) return ClaudeProgram(node, [script]);
    }
    return null;
  }

  /// The newest copy that comes with Anthropic's own editor extension.
  static ClaudeProgram? _editorExtension(String home, String name) {
    final version = RegExp(r'^anthropic\.claude-code-(\d+)\.(\d+)\.(\d+)');
    List<int>? best;
    String? exe;
    for (final editor in [
      '.vscode', '.vscode-insiders', '.antigravity', '.antigravity-ide',
    ]) {
      final dir = Directory(p.join(home, editor, 'extensions'));
      final List<FileSystemEntity> found;
      try {
        found = dir.listSync();
      } on FileSystemException {
        continue;
      }
      for (final d in found) {
        final m = version.firstMatch(p.basename(d.path));
        if (m == null) continue;
        final v = [for (var i = 1; i <= 3; i++) int.parse(m[i]!)];
        final f = p.join(d.path, 'resources', 'native-binary', name);
        if ((best == null || _newer(v, best)) && File(f).existsSync()) {
          best = v;
          exe = f;
        }
      }
    }
    return exe == null ? null : ClaudeProgram(exe);
  }

  static bool _newer(List<int> a, List<int> b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return a[i] > b[i];
    }
    return false;
  }

  /// The environment for Claude Code. API keys, other providers, and traces of
  /// a surrounding Claude session are left out, so that it uses the sign-in
  /// for the user's plan.
  static Map<String, String> environment([Map<String, String>? from]) {
    const keep = {'CLAUDE_CONFIG_DIR', 'CLAUDE_CODE_GIT_BASH_PATH'};
    return {
      for (final e in (from ?? Platform.environment).entries)
        if (keep.contains(e.key.toUpperCase()) ||
            !e.key.toUpperCase().startsWith(RegExp('ANTHROPIC_|CLAUDE')))
          e.key: e.value,
    };
  }

  Future<ProcessResult> run(List<String> args, String folder) async {
    final proc = await Process.start(exe, [...prefix, ...args],
        workingDirectory: folder,
        environment: environment(),
        includeParentEnvironment: false);
    unawaited(proc.stdin.close().catchError((_) {}));
    final out = proc.stdout.transform(const Utf8Decoder(allowMalformed: true)).join();
    final err = proc.stderr.transform(const Utf8Decoder(allowMalformed: true)).join();
    final code = await proc.exitCode.timeout(const Duration(seconds: 30),
        onTimeout: () {
      proc.kill();
      return -1;
    });
    return ProcessResult(proc.pid, code, await out, await err);
  }

  /// Whether Claude Code keeps this conversation for this very folder. It would
  /// also go on with one of another folder, whose files it then has in mind.
  bool keeps(String session, String folder, {Map<String, String>? env}) {
    env ??= environment();
    final home = env[_windows ? 'USERPROFILE' : 'HOME'];
    final config = env['CLAUDE_CONFIG_DIR'] ??
        (home == null ? null : p.join(home, '.claude'));
    return config != null &&
        File(p.join(config, 'projects',
                folder.replaceAll(RegExp('[^a-zA-Z0-9]'), '-'), '$session.jsonl'))
            .existsSync();
  }

  /// For the user to paste into PowerShell.
  String command(String args) =>
      prefix.isNotEmpty ? 'claude $args' : '& "$exe" $args';
}

/// Files that make Claude Code start programs from the project by itself.
/// Claude Code asks about them in a terminal, but not when an app starts it.
List<String> claudeProjectFiles(String root, {String? home}) {
  home ??= Platform.environment[Platform.isWindows ? 'USERPROFILE' : 'HOME'];
  final found = <String>[];
  for (var dir = root;; dir = p.dirname(dir)) {
    for (final name in [
      '.mcp.json',
      // In the home folder these are the user's own settings.
      if (home == null || !p.equals(dir, home)) ...[
        p.join('.claude', 'settings.json'),
        p.join('.claude', 'settings.local.json'),
      ],
    ]) {
      final f = p.join(dir, name);
      if (File(f).existsSync()) found.add(p.equals(dir, root) ? name : f);
    }
    if (p.equals(dir, p.dirname(dir))) return found;
  }
}
