import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'build_commands.dart';
import 'chat.dart';
import 'claude_program.dart';
import 'db/database.dart';
import 'db/db_tools.dart';
import 'memory.dart';
import 'settings.dart';
import 'tools.dart';
import 'windows_job.dart';
import 'workspace.dart';

class _ClaudeError implements Exception {
  _ClaudeError(this.message);
  final String message;
}

/// A chat with Claude, through the user's own installed and signed-in Claude
/// Code. One process per chat, which talks in lines of JSON as described for
/// Anthropic's Agent SDK.
class ClaudeChat extends ChatSession {
  ClaudeChat({
    required this.workspace,
    required this.settings,
    this.saveFile,
    this.memory,
    this.databases,
    ClaudeProgram? Function()? find,
    this.stopWait = const Duration(seconds: 5),
  }) : _find = find ?? (() => ClaudeProgram.find(chosen: settings.claudePath)) {
    _restore();
  }

  @override
  final Workspace workspace;
  final Settings settings;
  final File? saveFile;
  final Memory? memory;
  final Databases? databases;

  /// The name that Claude Code has for the database tools of this app.
  static const _server = 'dats_coding_databases';

  /// Whether the running process was given them.
  bool _databasesGiven = false;
  bool get _hasDatabases =>
      databases?.anyFor(claude: true) ?? false;

  /// What Claude was last told about the chosen database. The tools stay the
  /// same when the choice changes, so the process can go on.
  String _choiceTold = '';

  /// The database tools at work, to stop them.
  final Map<String, (ToolItem, Completer<void>)> _calls = {};

  /// The memory as Claude knows it.
  String _memorySeen = '';
  final ClaudeProgram? Function() _find;

  /// How long Claude Code gets to stop by itself.
  final Duration stopWait;

  @override
  final List<ChatItem> items = [];
  @override
  bool busy = false;

  /// Claude Code keeps the conversation under this id.
  String? sessionId;
  String _model = '';
  String _note = '';

  ChatBlock? _block;
  ClaudeProgram? _program;
  String _permissionMode = 'default';
  bool _snapshots = false;
  Process? _proc;
  WindowsJob? _job;
  bool _stopping = false;

  /// A message that Claude Code has not been given yet.
  String? _undelivered;
  Completer<void>? _turn;
  int _nextId = 0;
  final Map<String, Completer<Map<String, dynamic>>> _replies = {};
  final Map<String, ToolItem> _requests = {};
  final Map<String, ToolItem> _tools = {};
  final Set<String> _allowed = {};

  AssistantItem? _live;
  final Set<String> _streamed = {};

  @override
  String get kind => 'claude';
  @override
  String get emptyTitle => 'Claude';
  @override
  String get hint => 'Ask Claude about the code in ${workspace.name}, or say '
      'what to change.';
  @override
  String get status => _note.isNotEmpty
      ? _note
      : 'Claude, through Claude Code${_model.isEmpty ? '' : ' ($_model)'}';
  @override
  ChatBlock? get block => _block;

  // ---- Checks before anything is sent ----

  @override
  Future<void> prepare() async {
    if (_proc == null && !busy) await _check();
  }

  Future<bool> _check() async {
    _block = null;
    _note = 'Checking Claude Code…';
    notifyListeners();
    try {
      _block = await _problem();
    } on ProcessException catch (e) {
      _block = _again('Claude Code could not start: ${e.message}');
    } finally {
      _note = '';
      notifyListeners();
    }
    return _block == null;
  }

  ChatBlock _again(String text, {String? copy}) => ChatBlock(text,
      copy: copy, action: 'Check again', onAction: () async => _check());

  Future<ChatBlock?> _problem() async {
    final program = _program = _find();
    if (program == null) {
      return _again(
          settings.claudePath.isEmpty
              ? 'Claude chats use Claude Code, which was not found on this PC. '
                  'Install it from the page below and sign in, or enter where '
                  'it is in Settings.'
              : 'There is no Claude Code program (claude.exe) at the place '
                  'entered in Settings.',
          copy: 'https://code.claude.com/docs/en/setup');
    }
    // Asked before Claude Code runs in the folder at all.
    final files = claudeProjectFiles(workspace.root);
    final trust = '${workspace.root}|${files.join('|')}';
    if (files.isNotEmpty && !settings.claudeFolders.contains(trust)) {
      return ChatBlock(
          'This project has settings for Claude Code that can start programs '
          'on your PC without asking:\n\n${files.join('\n')}\n\n'
          'Continue only if you trust this project.',
          action: 'Trust this project', onAction: () async {
        await settings
            .set('claudeFolders', [...settings.claudeFolders, trust]);
        await _check();
      });
    }
    return _signIn(program);
  }

  /// Uses only the kind of sign-in. The answer also has the account's email
  /// address, so it must not be shown or logged.
  Future<ChatBlock?> _signIn(ClaudeProgram program) async {
    final r = await program.run(['auth', 'status'], workspace.root);
    final Object? j;
    try {
      j = jsonDecode('${r.stdout}');
    } on FormatException {
      return _again('Claude Code did not say whether you are signed in. It may '
          'be too old. Update it, then check again.');
    }
    final method = j is Map ? j['authMethod'] : null;
    if (j is! Map || j['loggedIn'] != true || method == 'none') {
      return _signedOut();
    }
    final provider = j['apiProvider'] ?? 'firstParty';
    if (!const {'claude.ai', 'oauth_token'}.contains(method) ||
        provider != 'firstParty') {
      return _wrongAccount();
    }
    final help = await program.run(['--help'], workspace.root);
    _permissionMode =
        '${help.stdout}'.contains('"manual"') ? 'manual' : 'default';
    _snapshots = '${help.stdout}'.contains('--system-prompt-snapshot');
    return null;
  }

  ChatBlock _signedOut() => _again(
      'Claude Code is not signed in. Run this command in PowerShell, sign in '
      'with your Claude account, then check again.',
      copy: _program?.command('auth login') ?? 'claude auth login');

  ChatBlock _wrongAccount() => _again(
      'Claude Code is set up to use an API key or another provider, not your '
      'Claude plan. Nothing was sent. Remove that setting from Claude Code, or '
      'sign in with your Claude account using this command, then check again.',
      copy: _program?.command('auth login') ?? 'claude auth login');

  // ---- The conversation ----

  @override
  Future<void> send(String text) async {
    text = text.trim();
    if (busy || text.isEmpty || _block != null) return;
    items.add(UserItem(text));
    await _deliver(text);
  }

  @override
  Future<void> resume() async {
    if (busy || _block != null) return;
    await _deliver(_undelivered ?? 'Continue.');
  }

  Future<void> _deliver(String text) async {
    _undelivered = text;
    _stopping = false;
    busy = true;
    notifyListeners();
    _save();
    try {
      if (_proc != null &&
          ((memory?.text ?? '') != _memorySeen ||
              _hasDatabases != _databasesGiven)) {
        await _retire();
      }
      if (_proc == null) {
        if (!await _check()) throw _ClaudeError('Your message was not sent yet.');
        if (!_stopping && !closed) await _start();
      }
      if (_stopping || closed) {
        _notice('Stopped.');
        return;
      }
      _undelivered = null;
      _liveItem(); // Shows that Claude is at work.
      final turn = _turn = Completer<void>();
      final choice =
          _databasesGiven ? databases!.describeChoice(claude: true) : '';
      _write({
        'type': 'user',
        'message': {
          'role': 'user',
          'content': choice == _choiceTold
              ? text
              : [
                  {
                    'type': 'text',
                    'text': '[Note from the app DATS Coding, not from the '
                        'user: ${choice.isEmpty ? 'There are no databases any '
                            'more.' : choice}]',
                  },
                  {'type': 'text', 'text': text},
                ],
        },
        'parent_tool_use_id': null,
        'session_id': 'default',
      });
      _choiceTold = choice;
      await turn.future;
    } on _ClaudeError catch (e) {
      _stopping
          ? _notice('Stopped.')
          : _notice(e.message, error: true, canContinue: true);
    } finally {
      _turn = null;
      _endTurn();
    }
  }

  void _notice(String text, {bool error = false, bool canContinue = false}) =>
      items.add(NoticeItem(text, error: error, canContinue: canContinue));

  void _endTurn() {
    _endLive();
    for (final i in items) {
      if (i is ToolItem &&
          (i.status == ToolStatus.running || i.status == ToolStatus.waiting)) {
        // Everything that was carried out has a result by now.
        i.status = _stopping ? ToolStatus.declined : ToolStatus.failed;
        i.progress = '';
      }
    }
    _note = '';
    busy = false;
    _save();
    if (!closed) onFilesChanged?.call();
    notifyListeners();
  }

  @override
  void stop() {
    if (!busy || _stopping) return;
    _stopping = true;
    declineAll();
    _endCalls();
    final proc = _proc;
    if (proc == null) return; // [_deliver] sees it.
    if (_turn == null && _undelivered != null) return _kill();
    unawaited(_control({'subtype': 'interrupt'}).then((_) {}, onError: (_) {}));
    Timer(stopWait, () {
      if (busy && identical(proc, _proc)) _kill();
    });
    notifyListeners();
  }

  @override
  void close() {
    final working = busy;
    _save();
    super.close();
    if (working) {
      _kill();
    } else {
      // It ends by itself when there is nothing more to read.
      unawaited(_proc?.stdin.close().catchError((_) {}));
    }
  }

  void _kill() {
    if (_job?.terminate() ?? false) return;
    _proc?.kill(ProcessSignal.sigkill);
  }

  // ---- The process ----

  Future<void> _start() async {
    final program = _program!;
    _memorySeen = memory?.text ?? '';
    _databasesGiven = _hasDatabases;
    final Process proc;
    try {
      proc = await Process.start(
          program.exe,
          [
            ...program.prefix,
            '-p',
            '--input-format', 'stream-json',
            '--output-format', 'stream-json',
            '--verbose',
            '--include-partial-messages',
            '--permission-prompt-tool', 'stdio',
            '--permission-mode', _permissionMode,
            if (memory != null) ...[
              '--append-system-prompt', _memoryPrompt(memory!),
              // Otherwise a chat that goes on keeps the text it began with.
              if (_snapshots) ...['--system-prompt-snapshot', 'off'],
            ],
            if (_databasesGiven) ...[
              '--mcp-config',
              jsonEncode({
                'mcpServers': {
                  _server: {'type': 'sdk', 'name': _server},
                },
              }),
              // The app itself asks before a change, see [DatabaseCall].
              '--allowedTools',
              [for (final t in databaseTools) 'mcp__${_server}__$t'].join(','),
            ],
            if (sessionId != null) ...['--resume', sessionId!],
          ],
          workingDirectory: workspace.root,
          environment: ClaudeProgram.environment(),
          includeParentEnvironment: false);
    } on ProcessException catch (e) {
      throw _ClaudeError('Claude Code could not start: ${e.message}');
    }
    _proc = proc;
    _job = Platform.isWindows ? WindowsJob.around(proc.pid) : null;
    if (closed || _stopping) _kill();
    unawaited(proc.stdin.done.catchError((_) {}));
    var errors = '';
    final reading = Future.wait([
      proc.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .forEach((l) {
        if (identical(proc, _proc)) _line(l);
      }),
      proc.stderr.transform(const Utf8Decoder(allowMalformed: true)).forEach((s) {
        errors += s;
        if (errors.length > 2000) errors = errors.substring(errors.length - 2000);
      }),
    ]);
    unawaited(proc.exitCode.then((code) async {
      await reading.timeout(const Duration(seconds: 2), onTimeout: () => []);
      _ended(proc, code, errors.trim());
    }));
    final hello = await _control({'subtype': 'initialize', 'hooks': null})
        .timeout(const Duration(seconds: 60), onTimeout: () {
      _kill();
      throw _ClaudeError('Claude Code did not answer.');
    });
    final account = hello['account'];
    if (account is Map &&
        (!_isPlan(account['apiKeySource']) ||
            (account['apiProvider'] ?? 'firstParty') != 'firstParty')) {
      _refuse();
      throw _ClaudeError('Your message was not sent.');
    }
  }

  String _memoryPrompt(Memory m) =>
      'You are running inside the app DATS Coding. The user keeps a memory '
      'that every chat on this PC shares, in the file ${m.file.path}\n'
      'In this app, "save to memory", "remember", and "forget" mean that file, '
      'not your own memory and not CLAUDE.md. Change it only when the user '
      'asks, with the Edit or Write tool and no other. It has the heading '
      '"# Memory" and one line for each fact, which starts with "- " and has '
      'at most ${Memory.maxFact} characters. Do not add a fact twice. '
      'When the value to save is not known, as in "save path to adb", find the '
      'real value first; if you cannot find it, say so and save nothing. Never '
      'save passwords or keys.\n'
      '${m.file.existsSync() ? '' : 'The file does not exist yet.\n'}'
      // The file was elsewhere when the app had its first name.
      '${sessionId == null ? '' : 'If this conversation names another path '
          'for it, that path is out of date.\n'}'
      '${Memory.notes(_memorySeen, Memory.maxShown)}';

  /// Ends the process between two turns. The next one takes up the same
  /// conversation, with the present memory.
  Future<void> _retire() async {
    final proc = _proc!;
    final job = _job;
    _proc = null;
    _job = null;
    _replies.clear();
    unawaited(proc.stdin.close().catchError((_) {}));
    await proc.exitCode.timeout(stopWait, onTimeout: () {
      if (!(job?.terminate() ?? false)) proc.kill(ProcessSignal.sigkill);
      return -1;
    });
    job?.close();
  }

  static bool _isPlan(Object? apiKeySource) =>
      apiKeySource == null || apiKeySource == 'none' || apiKeySource == '';

  void _refuse() {
    _block = _wrongAccount();
    final turn = _turn;
    if (turn != null && !turn.isCompleted) {
      turn.completeError(_ClaudeError('Stopped, because Claude Code was using '
          'an API key or another provider instead of your Claude plan.'));
    }
    _kill();
  }

  void _ended(Process proc, int code, String errors) {
    if (!identical(proc, _proc)) return;
    _proc = null;
    _job?.close();
    _job = null;
    final problem = _ClaudeError(_explain(
        errors.isEmpty ? 'It ended with exit code $code.' : errors, null));
    for (final r in [..._replies.values]) {
      if (!r.isCompleted) r.completeError(problem);
    }
    _replies.clear();
    _dropRequests();
    final turn = _turn;
    if (turn != null) {
      if (!turn.isCompleted) turn.completeError(problem);
    } else if (busy && _undelivered == null) {
      _notice(_stopping ? 'Stopped.' : problem.message,
          error: !_stopping, canContinue: !_stopping);
      _endTurn();
    }
  }

  void _dropRequests() {
    _endCalls();
    final waiting = [..._requests.values];
    _requests.clear();
    for (final i in waiting) {
      answer(i, Approval.declined);
    }
  }

  void _endCalls() {
    for (final (_, cancel) in [..._calls.values]) {
      if (!cancel.isCompleted) cancel.complete();
    }
  }

  void _write(Map<String, dynamic> message) =>
      _proc?.stdin.add(utf8.encode('${jsonEncode(message)}\n'));

  Future<Map<String, dynamic>> _control(Map<String, dynamic> request) {
    final id = 'app_${_nextId++}';
    final reply = _replies[id] = Completer();
    _write({'type': 'control_request', 'request_id': id, 'request': request});
    return reply.future;
  }

  void _respond(String id, Map<String, dynamic> response) => _write({
        'type': 'control_response',
        'response': {
          'subtype': 'success',
          'request_id': id,
          'response': response,
        },
      });

  void _line(String line) {
    if (line.trim().isEmpty) return;
    try {
      final j = jsonDecode(line);
      if (j is Map<String, dynamic>) _handle(j);
    } on FormatException {
      // Not a message.
    } on TypeError catch (e) {
      debugPrint('Unexpected message from Claude Code: $e');
    }
  }

  void _handle(Map<String, dynamic> j) {
    switch (j['type']) {
      case 'control_response':
        final r = j['response'] as Map;
        final reply = _replies.remove(r['request_id']);
        if (reply == null || reply.isCompleted) return;
        if (r['subtype'] == 'success') {
          final body = r['response'];
          reply.complete(body is Map ? body.cast<String, dynamic>() : {});
        } else {
          reply.completeError(
              _ClaudeError('Claude Code refused: ${r['error']}'));
        }
      case 'control_request':
        final id = j['request_id'].toString();
        final r = (j['request'] as Map).cast<String, dynamic>();
        if (r['subtype'] == 'can_use_tool') {
          _begin();
          unawaited(_ask(id, r));
        } else if (r['subtype'] == 'mcp_message') {
          unawaited(_serve(id, r['server_name'], _map(r['message'])));
        } else {
          _write({
            'type': 'control_response',
            'response': {
              'subtype': 'error',
              'request_id': id,
              'error': 'Not supported by this app',
            },
          });
        }
      case 'control_cancel_request':
        final id = j['request_id'].toString();
        if (_calls[id] case (final item, final cancel)) {
          if (!cancel.isCompleted) cancel.complete();
          answer(item, Approval.declined);
          return;
        }
        final item = _requests.remove(id);
        if (item == null) return;
        item
          ..status = ToolStatus.declined
          ..result = 'Claude Code withdrew this question.';
        answer(item, Approval.declined);
        notifyListeners();
      case 'system':
        _system(j);
      case 'stream_event' when j['parent_tool_use_id'] == null:
        _begin();
        _stream((j['event'] as Map).cast<String, dynamic>());
      case 'assistant' || 'user':
        _begin();
        _message(j);
      case 'result':
        _result(j);
    }
  }

  /// Claude Code can also start working by itself, for example when a command
  /// in the background ends.
  void _begin() {
    if (busy) return;
    _stopping = false;
    busy = true;
    notifyListeners();
  }

  void _system(Map<String, dynamic> j) {
    switch (j['subtype']) {
      case 'init':
        if (!_isPlan(j['apiKeySource'])) return _refuse();
        sessionId = j['session_id']?.toString() ?? sessionId;
        _model = j['model']?.toString() ?? _model;
        _save();
      case 'api_retry':
        _note = 'Claude is not answering. Trying again…';
      case 'compact_boundary':
        _notice('Claude shortened the earlier part of this chat.');
      default:
        return;
    }
    notifyListeners();
  }

  void _stream(Map<String, dynamic> e) {
    switch (e['type']) {
      case 'message_start':
        _note = '';
        final id = (e['message'] as Map?)?['id'];
        if (id != null) _streamed.add(id.toString());
      case 'content_block_start':
        final type = (e['content_block'] as Map?)?['type'];
        if (type != 'text' && type != 'thinking') return;
        // Thinking after an answer belongs to the next piece of the reply.
        if (type == 'thinking' && (_live?.text.isNotEmpty ?? false)) _endLive();
        final live = _liveItem();
        if (type == 'text' && live.text.isNotEmpty) live.text += '\n\n';
      case 'content_block_delta':
        final d = e['delta'] as Map;
        if (d['type'] == 'text_delta') {
          _liveItem().text += d['text'].toString();
        } else if (d['type'] == 'thinking_delta') {
          _liveItem().reasoning += d['thinking'].toString();
        } else {
          return;
        }
        final now = DateTime.now();
        if (now.difference(_lastPaint).inMilliseconds < 60) return;
        _lastPaint = now;
      case 'message_stop':
        _endLive();
      default:
        return;
    }
    notifyListeners();
  }

  DateTime _lastPaint = DateTime(0);

  AssistantItem _liveItem() {
    final live = _live;
    if (live != null) return live;
    final item = _live = AssistantItem();
    items.add(item);
    return item;
  }

  void _endLive() {
    final live = _live;
    _live = null;
    if (live == null) return;
    live.streaming = false;
    if (live.text.trim().isEmpty && live.reasoning.trim().isEmpty) {
      items.remove(live);
    }
  }

  void _message(Map<String, dynamic> j) {
    final m = j['message'] as Map;
    final content = m['content'];
    final blocks = content is List ? content.whereType<Map>() : const <Map>[];
    final parent = j['parent_tool_use_id'];
    if (parent != null && j['type'] == 'assistant') {
      // Work of a helper that Claude started: one quiet line is enough.
      for (final b in blocks) {
        if (b['type'] != 'tool_use') continue;
        _tools[parent]?.progress = _title(b['name'].toString(), _map(b['input']));
        notifyListeners();
      }
      return;
    }
    if (j['type'] == 'assistant') {
      for (final b in blocks) {
        if (b['type'] == 'tool_use') {
          _endLive();
          _tool(b['id'].toString(), b['name'].toString(), _map(b['input']));
        } else if (b['type'] == 'text' && !_streamed.contains(m['id'])) {
          _endLive();
          items.add(AssistantItem()
            ..text = b['text'].toString()
            ..streaming = false);
        }
      }
    } else {
      for (final b in blocks) {
        final item = _tools[b['tool_use_id']];
        if (b['type'] != 'tool_result' || item == null) continue;
        item.progress = '';
        if (item.status == ToolStatus.declined) continue;
        item.result = _plain(b['content']);
        item.status =
            b['is_error'] == true ? ToolStatus.failed : ToolStatus.done;
        if (item.memory && item.status == ToolStatus.done) {
          // Claude made this change, so it does not have to be told.
          _memorySeen = memory!.text;
        }
        if (item.kind != ToolKind.question) onFilesChanged?.call();
      }
    }
    notifyListeners();
  }

  static Map<String, dynamic> _map(Object? o) =>
      o is Map ? o.cast<String, dynamic>() : {};

  static String _plain(Object? content) => content is List
      ? [
          for (final c in content)
            if (c is Map) c['text']?.toString() ?? '[${c['type']}]',
        ].join('\n')
      : content?.toString() ?? '';

  void _result(Map<String, dynamic> j) {
    sessionId = j['session_id']?.toString() ?? sessionId;
    if (_stopping) {
      _notice('Stopped.');
    } else if (j['is_error'] == true ||
        '${j['subtype']}'.startsWith('error')) {
      final errors = j['errors'];
      final text = (j['result'] ??
              (errors is List ? errors.join('\n') : null) ??
              j['subtype'])
          .toString();
      // The same text can already be there as an answer.
      final last = items.lastOrNull;
      if (last is AssistantItem && last.text.trim() == text.trim()) {
        items.removeLast();
      }
      _notice(_explain(text, j['api_error_status']),
          error: true, canContinue: true);
    }
    final turn = _turn;
    if (turn == null) {
      if (busy && _undelivered == null) _endTurn();
    } else if (!turn.isCompleted) {
      turn.complete();
    }
  }

  /// Puts an error in plain words, followed by what Claude Code said.
  String _explain(String text, Object? status) {
    bool has(String pattern) =>
        RegExp(pattern, caseSensitive: false).hasMatch(text);
    if (has('No conversation found')) {
      sessionId = null;
      _undelivered = items.whereType<UserItem>().lastOrNull?.text;
      return 'Claude Code no longer has this conversation, so it cannot be '
          'continued. Your next message starts a new one in this tab, without '
          'the messages above.';
    }
    if (status == 401 ||
        has(r'/login|not logged in|authentication_error|OAuth token|'
            'Invalid API key')) {
      _block = _signedOut();
      _kill();
      return 'Claude Code needs you to sign in again.\n$text';
    }
    if (status == 429 || has('(usage|session|weekly|hit your|rate) ?limit')) {
      return 'Your Claude plan has reached a limit.\n$text';
    }
    if (has('ENOTFOUND|EAI_AGAIN|ECONNREFUSED|ECONNRESET|ETIMEDOUT|'
        'fetch failed|connection error|unable to connect|network error')) {
      return 'Cannot reach Claude. Check your internet connection.\n$text';
    }
    return 'Claude Code reported a problem.\n$text';
  }

  // ---- Tools and approvals ----

  ToolItem _tool(String id, String name, Map<String, dynamic> input) =>
      _tools.putIfAbsent(id, () {
        final item = ToolItem(name, input,
            title: _title(name, input),
            kind: switch (name) {
              'Edit' || 'Write' => ToolKind.edit,
              'Bash' || 'PowerShell' => ToolKind.command,
              'AskUserQuestion' => ToolKind.question,
              _ when name.startsWith('mcp__${_server}__') => ToolKind.database,
              _ => ToolKind.other,
            });
        items.add(item);
        return item;
      });

  String _path(Object? path) {
    final s = path?.toString() ?? '';
    return p.isWithin(workspace.root, s) ? workspace.relative(s) : s;
  }

  String _title(String name, Map<String, dynamic> a) => switch (name) {
        'Read' => 'Read ${_path(a['file_path'])}',
        'Edit' => 'Edit ${_path(a['file_path'])}',
        'Write' => 'Write ${_path(a['file_path'])}',
        'Bash' || 'PowerShell' => 'Run ${a['command']}',
        'Grep' => 'Search for "${a['pattern']}"',
        'Glob' => 'Find files ${a['pattern']}',
        'WebFetch' => 'Open ${a['url']}',
        'WebSearch' => 'Search the web for "${a['query']}"',
        'Task' || 'Agent' => 'Helper: ${a['description']}',
        'AskUserQuestion' => 'Question',
        'mcp__${_server}__query_database' =>
          queryTitle(a['connection'], '${a['sql']}'),
        'mcp__${_server}__describe_database' =>
          'Look at the tables in ${a['connection'] ?? 'the database'}',
        'mcp__${_server}__list_databases' => 'List databases',
        _ => name,
      };

  /// Works out what an edit does, for the diff. Returns whether it is an
  /// ordinary change in the open folder, which may go ahead without asking.
  bool _plan(ToolItem item, Map<String, dynamic> input) {
    final path = input['file_path']?.toString() ?? '';
    item.memory = memory?.isAt(path) ?? false;
    final old = input['old_string']?.toString().replaceAll('\r\n', '\n');
    final fresh = (input[item.name == 'Edit' ? 'new_string' : 'content'] ?? '')
        .toString()
        .replaceAll('\r\n', '\n');
    // What was asked for, in case the file itself cannot be compared.
    item.change = FileChange(path, old == null ? null : TextFile(old), fresh);
    item.canAlways = false;
    try {
      final relative = item.memory
          ? 'memory'
          : workspace.relative(workspace.resolve(path, forWrite: true));
      final before =
          item.memory ? memory!.load() : workspace.readIfExists(path);
      final String after;
      if (item.name == 'Write') {
        after = fresh;
      } else {
        if (before == null || old == null || old.isEmpty) return false;
        final count = old.allMatches(before.text).length;
        final all = input['replace_all'] == true;
        if (count == 0 || (count > 1 && !all)) return false;
        after = all
            ? before.text.replaceAll(old, fresh)
            : before.text.replaceFirst(old, fresh);
      }
      item.change = FileChange(relative, before, after);
      if (item.memory) {
        item.title = Memory.describe(before?.text, after);
        return false; // [_ask] decides.
      }
      // These decide what Claude Code itself may do, so they always ask.
      final parts = p.split(p.normalize(relative).toLowerCase());
      if (parts.contains('.claude') || parts.last == '.mcp.json') return false;
      return item.canAlways = true;
    } on ToolError {
      if (!item.memory && !p.isWithin(workspace.root, path)) {
        item.title = '${item.title} (outside this folder)';
      }
      return false;
    } on FileSystemException {
      return false;
    }
  }

  /// Whether the edit would now do something else than what was shown.
  bool _changedSince(ToolItem item, Map<String, dynamic> input) {
    final now = ToolItem(item.name, input);
    _plan(now, input);
    return now.change?.after != item.change?.after ||
        now.change?.before?.text != item.change?.before?.text;
  }

  /// Whether a request is to run a command here, with nothing unusual about it.
  bool _isOrdinary(Map<String, dynamic> request) {
    final input = _map(request['input']);
    if (request['blocked_path'] != null) return false;
    for (final MapEntry(:key, :value) in input.entries) {
      switch (key) {
        case 'command' || 'description' || 'timeout' || 'run_in_background':
          break;
        case 'dangerouslyDisableSandbox':
          if (value != false) return false;
        case 'cwd' || 'workdir' || 'working_directory' || 'workingDirectory':
          try {
            workspace.resolve(value.toString());
          } on Exception {
            return false;
          }
        default:
          return false; // It may change what the command does.
      }
    }
    return true;
  }

  static List<Question> _questions(Map<String, dynamic> input) => [
        for (final q in (input['questions'] as List?) ?? const [])
          if (q is Map)
            Question(
              q['question'].toString(),
              [
                for (final o in (q['options'] as List?) ?? const [])
                  if (o is Map)
                    (
                      label: o['label'].toString(),
                      description: o['description']?.toString() ?? '',
                    ),
              ],
              multiple: q['multiSelect'] == true,
            ),
      ];

  Future<void> _ask(String id, Map<String, dynamic> r) async {
    final input = _map(r['input']);
    _endLive();
    final item = _tool(
        r['tool_use_id']?.toString() ?? id, r['tool_name'].toString(), input);
    final command = '${item.name}\n${input['command']}';
    var allowed = false;
    switch (item.kind) {
      case ToolKind.edit:
        allowed = _plan(item, input) && settings.autoApproveEdits;
        if (item.memory) {
          allowed = item.change?.path == 'memory' && memoryAskedFor;
        }
      case ToolKind.command:
        allowed = _allowed.contains(command);
        final text = input['command'];
        if (!allowed && text is String && _isOrdinary(r)) {
          final bash = item.name != 'PowerShell';
          final list = settings.buildCommands;
          if (settings.autoRunBuilds &&
              isBuildCommand(text, list, workspace, bash: bash)) {
            allowed = item.unasked = true;
          } else {
            item.listLine = buildLineFor(text, list, workspace, bash: bash);
          }
        }
      case ToolKind.question:
        item.questions = _questions(input);
      case ToolKind.database:
        // Asked about when it is carried out, by [_database].
        allowed = databaseTools
            .contains(item.name.substring('mcp__${_server}__'.length));
      case ToolKind.other:
        item.canAlways = false;
        // Claude has its text already, and must read it before an edit.
        allowed = item.name == 'Read' &&
            (memory?.isAt(input['file_path']?.toString() ?? '') ?? false);
    }
    if (_stopping) {
      return _respond(id, {'behavior': 'deny', 'message': 'The user stopped.'});
    }
    if (!allowed) {
      item.approval = Completer<Approval>();
      item.status = ToolStatus.waiting;
      _requests[id] = item;
      notifyListeners();
      final choice = await item.approval!.future;
      if (_requests.remove(id) == null) return; // Withdrawn.
      if (choice == Approval.declined) {
        item.status = ToolStatus.declined;
        _respond(id, {
          'behavior': 'deny',
          'message': _stopping
              ? 'The user stopped the work.'
              : 'The user declined this. Do not try it again; ask what they '
                  'want instead.',
        });
        notifyListeners();
        return;
      }
      if (item.kind == ToolKind.edit && _changedSince(item, input)) {
        item
          ..status = ToolStatus.failed
          ..result = 'The file changed in the meantime.';
        _respond(id, {
          'behavior': 'deny',
          'message': 'The file changed in the meantime. Read it again, then '
              'make the edit again.',
        });
        notifyListeners();
        return;
      }
      if (choice == Approval.listed && item.listLine != null) {
        item.note = await settings.addBuildCommand(item.listLine!);
      }
      if (choice == Approval.always && item.canAlways) {
        if (item.kind == ToolKind.command) _allowed.add(command);
        if (item.kind == ToolKind.edit) await settings.set('autoEdits', true);
      }
    }
    if (item.memory) {
      try {
        memory!.keepBackup();
      } on FileSystemException catch (e) {
        debugPrint('Could not keep a copy of the memory: ${e.message}');
      }
    }
    item.status = ToolStatus.running;
    _respond(id, {
      'behavior': 'allow',
      'updatedInput': item.kind == ToolKind.question
          ? {...input, 'answers': item.answers}
          : input,
    });
    notifyListeners();
  }

  // ---- The databases, as a tool server inside the app ----

  Future<void> _serve(
      String id, Object? server, Map<String, dynamic> message) async {
    final proc = _proc;
    final params = _map(message['params']);
    Map<String, dynamic>? result;
    if (server == _server && _databasesGiven) {
      result = switch (message['method']) {
        'initialize' => {
            'protocolVersion': params['protocolVersion'] ?? '2025-06-18',
            'capabilities': {'tools': <String, dynamic>{}},
            'serverInfo': {'name': _server, 'version': '1.0.0'},
            'instructions': databaseNote,
          },
        'tools/list' => {
            'tools': [
              for (final s in databaseSpecs)
                {
                  'name': s['function']['name'],
                  'description': s['function']['description'],
                  'inputSchema': s['function']['parameters'],
                },
            ],
          },
        'tools/call' => await _database(id, params),
        'ping' => {},
        _ when message['id'] == null => {}, // Only a notice.
        _ => null,
      };
    }
    if (!identical(proc, _proc)) return;
    _respond(id, {
      'mcp_response': {
        'jsonrpc': '2.0',
        'id': ?message['id'],
        if (result != null)
          'result': result
        else
          'error': {'code': -32601, 'message': 'Not supported by this app'},
      },
    });
  }

  Future<Map<String, dynamic>> _database(
      String id, Map<String, dynamic> params) async {
    Map<String, dynamic> answerWith(String text, {bool error = false}) => {
          'content': [
            {'type': 'text', 'text': text},
          ],
          'isError': error,
        };
    final tool = params['name'].toString();
    if (!databaseTools.contains(tool)) {
      return answerWith('There is no tool "$tool".', error: true);
    }
    _begin();
    _endLive();
    final args = _map(params['arguments']);
    final name = 'mcp__${_server}__$tool';
    // The card that is there already, if Claude Code says or shows which.
    final use = _map(params['_meta'])['claudecode/toolUseId'];
    final item = use != null
        ? _tool(use.toString(), name, args)
        : _tools.values
                .where((i) =>
                    i.name == name &&
                    i.status == ToolStatus.running &&
                    !_calls.values.any((c) => identical(c.$1, i)) &&
                    jsonEncode(i.args) == jsonEncode(args))
                .firstOrNull ??
            _tool('call_$id', name, args);
    final cancel = Completer<void>();
    _calls[id] = (item, cancel);
    if (_stopping) cancel.complete();
    notifyListeners();
    try {
      final text = await DatabaseCall(databases!, item, tool, args,
          claude: true, cancel: cancel.future, approve: () async {
        if (cancel.isCompleted) return false;
        item
          ..approval = Completer<Approval>()
          ..status = ToolStatus.waiting;
        notifyListeners();
        final ok = await item.approval!.future == Approval.once;
        if (ok) item.status = ToolStatus.running;
        notifyListeners();
        return ok && !cancel.isCompleted;
      }).run();
      if (text == null) {
        item.status = ToolStatus.declined;
        return answerWith(
            cancel.isCompleted
                ? 'The user stopped the work. Nothing was run.'
                : 'The user declined this. Do not try it again; ask what they '
                    'want instead.',
            error: true);
      }
      item
        ..status = ToolStatus.done
        ..result = text;
      return answerWith(text);
    } on ToolError catch (e) {
      item
        ..status = ToolStatus.failed
        ..result = e.message;
      return answerWith(e.message, error: true);
    } finally {
      _calls.remove(id);
      notifyListeners();
    }
  }

  /// Only the memory: Claude Code keeps no copy of other files for the app.
  @override
  bool canUndo(ToolItem item) => item.memory;

  @override
  String? undo(ToolItem item) {
    final c = item.change;
    if (busy || c == null || !item.memory || item.undone) {
      return 'This change cannot be undone right now.';
    }
    final problem = memory!.undo(c.before, c.after);
    if (problem == null) item.undone = true;
    notifyListeners();
    return problem;
  }

  // ---- Between runs ----

  void _save() {
    final f = saveFile;
    if (f == null || closed) return;
    try {
      f.parent.createSync(recursive: true);
      final tmp = File('${f.path}.tmp')
        ..writeAsStringSync(
            jsonEncode({
              'kind': kind,
              'folder': workspace.root,
              'session': sessionId,
              'items': [
                for (final i in items)
                  if (i is! AssistantItem || '${i.text}${i.reasoning}'.isNotEmpty)
                  switch (i) {
                    UserItem() => {'type': 'user', 'text': i.text},
                    AssistantItem() => {
                        'type': 'claude',
                        'text': i.text,
                        'thinking': i.reasoning,
                      },
                    NoticeItem() => {
                        'type': 'notice',
                        'text': i.text,
                        'error': i.error,
                      },
                    ToolItem() => {
                        'type': 'tool',
                        'name': i.name,
                        'title': i.title,
                        'status': i.status.name,
                        'unasked': i.unasked,
                        'result': i.result.length > 20000
                            ? '${i.result.substring(0, 20000)}…'
                            : i.result,
                      },
                  },
              ],
            }),
            flush: true);
      tmp.renameSync(f.path);
    } on FileSystemException catch (e) {
      debugPrint('Could not save the chat: ${e.message}');
    }
  }

  void _restore() {
    final f = saveFile;
    if (f == null || !f.existsSync()) return;
    try {
      final j = jsonDecode(f.readAsStringSync()) as Map;
      sessionId = j['session'] as String?;
      for (final i in j['items'] as List) {
        final text = i['text']?.toString() ?? '';
        switch (i['type']) {
          case 'user':
            items.add(UserItem(text));
          case 'claude':
            items.add(AssistantItem()
              ..text = text
              ..reasoning = i['thinking'].toString()
              ..streaming = false);
          case 'notice':
            items.add(NoticeItem(text, error: i['error'] == true));
          case 'tool':
            final status = ToolStatus.values.byName(i['status']);
            items.add(ToolItem(i['name'], {}, title: i['title'])
              ..result = i['result']
              ..unasked = i['unasked'] == true
              // It was cut off if the app closed in the middle of it.
              ..status = status == ToolStatus.running ||
                      status == ToolStatus.waiting
                  ? ToolStatus.failed
                  : status);
        }
      }
    } catch (e) {
      debugPrint('Could not read the saved chat.');
      items.clear();
    }
  }
}
