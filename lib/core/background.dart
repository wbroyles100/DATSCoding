import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'command.dart';
import 'windows_job.dart';
import 'workspace.dart';

/// Commands of one chat that keep running while the chat goes on, such as a
/// server. All of them end with the chat.
class BackgroundCommands extends ChangeNotifier {
  static const maxRunning = 4;

  final List<BackgroundCommand> _all = [];
  int _next = 1;
  bool _closed = false;

  List<BackgroundCommand> get running => [
        for (final c in _all)
          if (c.running) c,
      ];

  Future<BackgroundCommand> start(String command, String folder) async {
    if (running.length >= maxRunning) {
      throw ToolError('$maxRunning commands are running already. Stop one '
          'with stop_command first.');
    }
    final Process proc;
    try {
      proc = await startShell(command, folder, input: true);
    } on ProcessException catch (e) {
      throw ToolError('The command could not start: ${e.message}');
    }
    final job = Platform.isWindows ? WindowsJob.around(proc.pid) : null;
    if (Platform.isWindows && job == null) {
      // Without it, something could be left behind.
      await endShell(proc, null);
      throw ToolError('The command could not start: Windows did not let the '
          'app keep hold of it.');
    }
    final c = BackgroundCommand._(_next++, command, folder, proc, job);
    if (_closed) {
      await c.stop();
      throw ToolError('The chat was closed.');
    }
    // The ones that ended long ago are of no more use.
    _all.removeWhere((o) => !o.running && o.id < c.id - 10);
    _all.add(c);
    unawaited(c.ended.then((_) {
      if (!_closed) notifyListeners();
    }));
    notifyListeners();
    return c;
  }

  BackgroundCommand find(int? id) =>
      _all.where((c) => c.id == id).firstOrNull ??
      (throw ToolError(_all.isEmpty
          ? 'There is no such command. Commands end when the chat or the app '
              'is closed. Start it again if it is needed.'
          : 'There is no command $id. These are known: '
              '${_all.map((c) => '${c.id} (${c.command})').join(', ')}.'));

  /// Ends all of them, for good.
  void close() {
    _closed = true;
    for (final c in running) {
      unawaited(c.stop());
    }
  }
}

class BackgroundCommand {
  BackgroundCommand._(
      this.id, this.command, this.folder, this._proc, this._job) {
    const decoder = Utf8Decoder(allowMalformed: true);
    final reading = Future.wait([
      _proc.stdout.transform(decoder).forEach(_add),
      _proc.stderr.transform(decoder).forEach(_add),
    ]);
    unawaited(_proc.stdin.done.catchError((_) {}));
    unawaited(_proc.exitCode.then((code) async {
      _exitCode = code;
      // Whatever it started ends with it.
      _job?.close();
      await reading.timeout(const Duration(seconds: 2), onTimeout: () => []);
      _ended.complete();
      _wake();
    }));
  }

  final int id;
  final String command;
  final String folder;
  final Process _proc;
  final WindowsJob? _job;

  int? _exitCode;
  bool _stopped = false;
  final _ended = Completer<void>();
  Future<void> get ended => _ended.future;
  bool get running => !_ended.isCompleted;

  /// Output that nobody has read yet.
  String _unread = '';
  bool _dropped = false;
  static const _keep = 60000, _atOnce = 12000;
  Completer<void> _news = Completer();

  void _wake() {
    if (!_news.isCompleted) _news.complete();
  }

  void _add(String s) {
    _unread += s;
    if (_unread.length > _keep * 2) {
      _unread = _unread.substring(_unread.length - _keep);
      _dropped = true;
    }
    _wake();
  }

  /// What came since the last time, and whether it still runs. Waits up to
  /// [wait] for something new, and then a moment for the rest of it.
  Future<String> read(Duration wait, Future<void> cancel) async {
    final until = DateTime.now().add(wait);
    while (running && _unread.trim().isEmpty) {
      final left = until.difference(DateTime.now());
      if (left <= Duration.zero) break;
      _news = Completer();
      var cancelled = false;
      await Future.any([
        _news.future,
        Future<void>.delayed(left),
        cancel.then((_) => cancelled = true),
      ]);
      if (cancelled) break;
    }
    if (running && wait > Duration.zero) {
      await Future.any(
          [Future<void>.delayed(const Duration(milliseconds: 400)), ended]);
    }
    return _take();
  }

  String _take() {
    var text = _unread;
    _unread = '';
    if (running) {
      // The rest of a control code can still be on its way.
      final part = RegExp('\x1b[^A-Za-z\x07]{0,40}\$').firstMatch(text);
      if (part != null) {
        _unread = text.substring(part.start);
        text = text.substring(0, part.start);
      }
    }
    text = withoutCodes(text).trim();
    final cut = _dropped || text.length > _atOnce;
    if (text.length > _atOnce) text = text.substring(text.length - _atOnce);
    _dropped = false;
    return [
      running
          ? 'Command $id is running.'
          : _stopped
              ? 'Command $id was stopped.'
              : 'Command $id has ended. Exit code: $_exitCode',
      if (cut) '[... earlier output left out ...]',
      text.isEmpty ? '(no new output)' : text,
    ].join('\n');
  }

  /// Sends [text] as it is.
  Future<void> send(String text) async {
    if (!running) throw ToolError('Command $id has ended.');
    try {
      _proc.stdin.add(utf8.encode(text));
      await _proc.stdin.flush();
    } on Exception {
      throw ToolError('Command $id does not take input any more.');
    }
  }

  Future<void> stop() async {
    if (!running) return;
    _stopped = true;
    await endShell(_proc, _job);
    await ended.timeout(const Duration(seconds: 5), onTimeout: () {});
  }

  /// Whether [text] is one of the keys of "flutter run" that only reload, end
  /// or explain it, and this is nothing but a "flutter run".
  bool isFlutterKey(String text) =>
      const {'r', 'R', 'q', 'h', 'c'}.contains(text) && isFlutterRun;

  bool get isFlutterRun =>
      RegExp(r'^\s*flutter(\.bat)?\s+run(\s[^;|&<>`$(){}\r\n]*)?$')
          .hasMatch(command);
}

final _codes = RegExp(
    // Colors and cursor movements, window titles, and other short ones.
    '\x1b\\[[0-?]*[ -/]*[@-~]|\x1b\\][^\x07\x1b]*(\x07|\x1b\\\\)|\x1b[@-_]?|'
    '\x9b[0-?]*[ -/]*[@-~]');

/// Program output as plain text: without control codes, and with only the last
/// state of a line that was written over, such as a progress bar.
String withoutCodes(String s) => s
    .replaceAll(_codes, '')
    .replaceAll('\r\n', '\n')
    .split('\n')
    .map((l) {
      final parts = l.split('\r').where((x) => x.isNotEmpty);
      return parts.isEmpty ? '' : parts.last;
    })
    .join('\n')
    .replaceAll(RegExp('[\x00-\x08\x0b-\x1f\x7f-\x9f]'), '');
