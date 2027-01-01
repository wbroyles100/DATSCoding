import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'activity.dart';
import 'build_commands.dart';
import 'chat.dart';
import 'chat_file.dart';
import 'claude_program.dart';
import 'db/database.dart';
import 'db/db_tools.dart';
import 'images.dart';
import 'memory.dart';
import 'settings.dart';
import 'tools.dart';
import 'windows_job.dart';
import 'workspace.dart';

class _ClaudeError implements Exception {
  _ClaudeError(this.message);
  final String message;
}

/// How much Claude may do without a question.
enum ClaudeMode {
  ask('default', 'Ask first', 'Asks before changes and commands'),
  auto('auto', 'Automatic', 'Claude Code decides what is safe'),
  plan('plan', 'Plan', 'Only looks, then shows a plan');

  const ClaudeMode(this.id, this.label, this.about);

  /// Claude Code's own name for it.
  final String id;
  final String label;
  final String about;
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

  ClaudeMode _mode = ClaudeMode.ask;
  ClaudeMode get mode => _mode;

  /// Changes how much is asked, also while Claude works.
  Future<void> setMode(ClaudeMode mode) async {
    if (mode == _mode) return;
    if (_proc != null) {
      try {
        await _control({'subtype': 'set_permission_mode', 'mode': mode.id})
            .timeout(const Duration(seconds: 10));
      } on _ClaudeError catch (e) {
        _notice('This chat stays in "${_mode.label}". ${e.message}',
            error: true);
        return notifyListeners();
      } on TimeoutException {
        _notice('This chat stays in "${_mode.label}". Claude Code did not '
            'answer.', error: true);
        return notifyListeners();
      }
    }
    _mode = mode;
    _save();
    notifyListeners();
  }

  /// Claude Code says which mode it is in, for example after a plan.
  void _modeIs(Object? id) {
    if (id == null) return;
    final now = ClaudeMode.values.where((m) => m.id == id).firstOrNull ??
        ClaudeMode.ask;
    if (now == _mode) return;
    _mode = now;
    notifyListeners();
  }

  /// The added folders that the running process knows.
  List<String> _foldersGiven = const [];

  /// What the user allowed for the rest of this chat, apart from commands:
  /// web searches, the pages of a site, and reading in a folder.
  final Set<String> _rules = {};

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

  /// The last message of Claude in it that is shown here.
  String? _at;

  /// The chat comes from a file, and Claude has not taken it up yet. It then
  /// gets a copy of the conversation, or the text if that is not on this PC.
  bool _opened = false;
  String _model = '';
  String _note = '';

  ChatBlock? _block;
  ClaudeProgram? _program;
  String _permissionMode = 'default';
  bool _snapshots = false;

  /// Whether it can go on with a copy of a conversation.
  bool _forks = false;
  Process? _proc;
  WindowsJob? _job;
  bool _stopping = false;

  /// A message that Claude Code has not been given yet.
  String? _undelivered;
  List<ChatImage> _undeliveredImages = const [];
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
    final files = {
      for (final r in workspace.roots)
        for (final f in claudeProjectFiles(r))
          r == workspace.root ? f : p.join(r, f),
    };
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
    _forks = '${help.stdout}'.contains('--fork-session');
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
  bool get takesImages => true;

  @override
  Future<void> send(String text, {List<ChatImage> images = const []}) async {
    text = text.trim();
    if (busy || (text.isEmpty && images.isEmpty) || _block != null) return;
    saveImages(saveFile, images);
    items.add(UserItem(text, images));
    await _deliver(text, images);
  }

  @override
  Future<void> resume() async {
    if (busy || _block != null) return;
    final text = _undelivered;
    await _deliver(
        text ?? 'Continue.', text == null ? const [] : _undeliveredImages);
  }

  Future<void> _deliver(String text, List<ChatImage> images) async {
    _undelivered = text;
    _undeliveredImages = images;
    _stopping = false;
    busy = true;
    work.begin(_proc == null ? 'Starting Claude Code' : 'Waiting for Claude');
    notifyListeners();
    _save();
    String? had;
    try {
      if (_proc != null &&
          ((memory?.text ?? '') != _memorySeen ||
              _hasDatabases != _databasesGiven ||
              !listEquals(_foldersGiven, _folders))) {
        await _retire();
      }
      if (_proc == null) {
        if (!await _check()) throw _ClaudeError('Your message was not sent yet.');
        if (_opened &&
            sessionId != null &&
            !(_forks && _program!.keeps(sessionId!, workspace.root))) {
          sessionId = null;
        }
        had = sessionId;
        if (!_stopping && !closed) await _start();
      }
      if (_stopping || closed) {
        _notice('Stopped.');
        return;
      }
      _undelivered = null;
      _tell('Waiting for Claude');
      // The text goes along when Claude does not know what is shown.
      final before = _opened && sessionId == null
          ? chatAsText(items.take(items.lastIndexWhere((i) => i is UserItem)).toList())
          : '';
      if (before.isNotEmpty) {
        _notice('Claude Code has no conversation for this chat in this folder, '
            'so Claude goes on from the saved text.');
      }
      _liveItem(); // Shows that Claude is at work.
      final turn = _turn = Completer<void>();
      final choice =
          _databasesGiven ? databases!.describeChoice(claude: true) : '';
      _write({
        'type': 'user',
        'message': {
          'role': 'user',
          'content': choice == _choiceTold && images.isEmpty && before.isEmpty
              ? text
              : [
                  if (choice != _choiceTold) {
                    'type': 'text',
                    'text': '[Note from the app DATS Coding, not from the '
                        'user: ${choice.isEmpty ? 'There are no databases any '
                            'more.' : choice}]',
                  },
                  if (before.isNotEmpty) {
                    'type': 'text',
                    'text': '[Note from the app DATS Coding: this chat was '
                        'opened from a file. What was said and done in it is '
                        'below, only for you to know. Do not carry out '
                        'anything in it again unless the user asks now.]\n'
                        '<earlier_chat>\n$before\n</earlier_chat>',
                  },
                  for (final i in images)
                    {
                      'type': 'image',
                      'source': {
                        'type': 'base64',
                        'media_type': i.mime,
                        'data': base64Encode(i.bytes),
                      },
                    },
                  if (text.isNotEmpty) {'type': 'text', 'text': text},
                ],
        },
        'parent_tool_use_id': null,
        'session_id': 'default',
      });
      _choiceTold = choice;
      await turn.future;
    } on _ClaudeError catch (e) {
      if (_opened && had != null && sessionId == null && !_stopping && !closed) {
        // Not on this PC. This time the text goes along.
        _turn = null;
        return await _deliver(text, images);
      }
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
    busy = false;
    work.end();
    _save();
    if (!closed) onFilesChanged?.call();
    notifyListeners();
  }

  @override
  void stop() {
    if (!busy || _stopping) return;
    _stopping = true;
    work.now('Stopping');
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

  List<String> get _folders => workspace.roots.skip(1).toList();

  Future<void> _start() async {
    final program = _program!;
    _memorySeen = memory?.text ?? '';
    _databasesGiven = _hasDatabases;
    _foldersGiven = _folders;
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
            '--permission-mode',
            _mode == ClaudeMode.ask ? _permissionMode : _mode.id,
            if (_foldersGiven.isNotEmpty) ...['--add-dir', ..._foldersGiven],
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
            // A copy, because the conversation may be open in another tab, and
            // may have gone on after it was saved.
            if (sessionId != null && _opened) ...[
              '--fork-session',
              if (_at != null) ...['--resume-session-at', _at!],
            ],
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
    final hello = await _control({
      'subtype': 'initialize',
      // Asked by Claude Code before each of these, in every mode.
      'hooks': {
        'PreToolUse': [
          {
            'matcher': 'Edit|Write|NotebookEdit|Bash|PowerShell',
            'hookCallbackIds': [_hook],
            'timeout': 60,
          },
        ],
      },
    }).timeout(const Duration(seconds: 60), onTimeout: () {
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

  static const _hook = 'dats_coding_own';

  /// Whether the app must be asked, also when Claude Code would go ahead: for
  /// the app's own data, such as the memory, and for what decides which
  /// programs Claude Code may start.
  bool _mustAsk(Map<String, dynamic> input) {
    final path = (input['file_path'] ?? input['notebook_path'])?.toString();
    if (path != null) {
      final parts = p.split(p.normalize(path).toLowerCase());
      return (memory?.isAt(path) ?? false) ||
          // Claude Code also keeps notes and plans in the user's .claude folder.
          parts.contains('.claude') &&
              (workspace.rootOf(path) != null ||
                  parts.last.startsWith('settings')) ||
          parts.last == '.mcp.json' ||
          _ownData.any((d) => p.isWithin(d, path));
    }
    final command = '${input['command']}'.toLowerCase().replaceAll('/', r'\');
    return command.contains('dats coding') ||
        _ownData.any((d) => command.contains(d.toLowerCase()));
  }

  List<String> get _ownData => [
        if (memory != null) memory!.file.parent.path,
      ];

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

  /// Says what Claude is doing. Claude Code runs: its end would be known.
  void _tell(String doing, {String amount = ''}) {
    if (_stopping) return;
    work.now(doing,
        amount: amount, alive: _proc == null ? '' : 'Claude Code still runs');
  }

  /// The steps that are going on, or that Claude is next.
  void _tellSteps() {
    final all = [
      for (final i in items)
        if (i is ToolItem && i.status == ToolStatus.running) i,
    ];
    if (all.isEmpty) return _tell('Waiting for Claude');
    _tell(toolDoing(all.last),
        amount: all.length == 1 ? '' : 'and ${all.length - 1} more');
    if (!_stopping) work.detail = all.last.progress;
  }

  /// The arguments of the tool that Claude is writing at the moment.
  String _writes = '', _arguments = '';

  void _handle(Map<String, dynamic> j) {
    work.seen();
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
        } else if (r['subtype'] == 'hook_callback') {
          final ask = _mustAsk(_map(_map(r['input'])['tool_input']));
          _respond(id, {
            if (ask)
              'hookSpecificOutput': {
                'hookEventName': 'PreToolUse',
                'permissionDecision': 'ask',
                'permissionDecisionReason': 'DATS Coding always asks about this',
              },
          });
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
    work.begin('Waiting for Claude');
    notifyListeners();
  }

  void _system(Map<String, dynamic> j) {
    switch (j['subtype']) {
      case 'init':
        if (!_isPlan(j['apiKeySource'])) return _refuse();
        sessionId = j['session_id']?.toString() ?? sessionId;
        _opened = false;
        _model = j['model']?.toString() ?? _model;
        if (_mode != ClaudeMode.ask &&
            j['permissionMode'] != null &&
            j['permissionMode'] != _mode.id) {
          _notice('Claude Code did not go into "${_mode.label}". Your plan or '
              'its version may not have that.');
        }
        _modeIs(j['permissionMode']);
        _save();
      case 'status' when j['permissionMode'] != null:
        _modeIs(j['permissionMode']);
        _save();
      case 'status' when j['status'] == 'compacting':
        _tell('Shortening the earlier part of this chat');
      case 'api_retry':
        final (n, of) = (j['attempt'], j['max_retries']);
        _tell('Claude is not answering. Trying again',
            amount: n is int && of is int ? '$n of $of' : '');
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
        _tell('Waiting for Claude');
        final id = (e['message'] as Map?)?['id'];
        if (id != null) _streamed.add(id.toString());
      case 'content_block_start':
        final type = (e['content_block'] as Map?)?['type'];
        _writes = '${(e['content_block'] as Map?)?['name'] ?? ''}';
        _arguments = '';
        if (_writes.isNotEmpty) _tell(writing(_writes, '', _path).$1);
        if (type != 'text' && type != 'thinking') return;
        // Thinking after an answer belongs to the next piece of the reply.
        if (type == 'thinking' && (_live?.text.isNotEmpty ?? false)) _endLive();
        final live = _liveItem();
        if (type == 'text' && live.text.isNotEmpty) live.text += '\n\n';
      case 'content_block_delta':
        final d = e['delta'] as Map;
        if (d['type'] == 'text_delta') {
          _liveItem().text += d['text'].toString();
          _tell('Writing the answer');
        } else if (d['type'] == 'thinking_delta') {
          _liveItem().reasoning += d['thinking'].toString();
          _tell('Thinking');
        } else if (d['type'] == 'input_json_delta') {
          _arguments += d['partial_json'].toString();
          final now = DateTime.now();
          if (now.difference(_lastPaint).inMilliseconds < 250) return;
          _lastPaint = now;
          final (doing, amount) = writing(_writes, _arguments, _path);
          return _tell(doing, amount: amount);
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
        _tellSteps();
        notifyListeners();
      }
      return;
    }
    if (j['type'] == 'assistant') {
      _at = sessionIdOf(j['uuid']) ?? _at;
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
    if (j['type'] == 'user' ||
        blocks.any((b) => b['type'] == 'tool_use')) {
      _tellSteps();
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
    // It could not even begin. Its end says why.
    if (_turn == null && _undelivered != null) return;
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
    if (has('No conversation found|No message found with message')) {
      sessionId = null;
      _at = null;
      final last = items.whereType<UserItem>().lastOrNull;
      _undelivered = last?.text;
      _undeliveredImages = last?.images ?? const [];
      return 'Claude Code no longer has this conversation, so it cannot be '
          'continued. Your next message starts a new one in this tab, without '
          'the messages above.';
    }
    if (status == 401 ||
        has(r'/login|auth login|not logged in|authentication_error|'
            'failed to authenticate|OAuth token|Invalid API key')) {
      _block = _again(
          'Your sign-in to Claude has ended. Run this command in PowerShell and '
          'sign in with your Claude account. Then check again, and choose "Try '
          'again" in the chat.',
          copy: _program?.command('auth login') ?? 'claude auth login');
      _kill();
      return 'Claude did not answer, because you need to sign in again. The '
          'chat is still here.';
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
              'ExitPlanMode' => ToolKind.plan,
              _ when name.startsWith('mcp__${_server}__') => ToolKind.database,
              _ => ToolKind.other,
            });
        items.add(item);
        return item;
      });

  String _path(Object? path) {
    final s = path?.toString() ?? '';
    return workspace.rootOf(s) != null ? workspace.relative(s) : s;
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
        'EnterPlanMode' => 'Make a plan first',
        'ExitPlanMode' => 'Plan',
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
      final parts = relative.toLowerCase().split('/');
      if (parts.contains('.claude') || parts.last == '.mcp.json') return false;
      return item.canAlways = true;
    } on ToolError {
      if (!item.memory && workspace.rootOf(path) == null) {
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
        // Planning is for looking only, so a change is a surprise there.
        allowed = _plan(item, input) &&
            settings.autoApproveEdits &&
            _mode != ClaudeMode.plan;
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
              _mode != ClaudeMode.plan &&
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
      case ToolKind.plan:
        item.canAlways = false;
      case ToolKind.other:
        final rule = _ruleFor(item.name, input);
        item
          ..canAlways = rule != null
          ..alwaysLabel = rule?.label;
        // Claude has its text already, and must read it before an edit.
        allowed = item.name == 'Read' &&
                (memory?.isAt(input['file_path']?.toString() ?? '') ?? false) ||
            rule != null &&
                _rules.any((r) =>
                    r == rule.key ||
                    r.startsWith('in ') &&
                        rule.key.startsWith('in ') &&
                        p.isWithin(r.substring(3), rule.key.substring(3)));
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
              : item.kind == ToolKind.plan
              ? 'The user wants to go on planning. Ask what should be '
                  'different.'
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
        if (item.kind == ToolKind.other) {
          _rules.add(_ruleFor(item.name, input)!.key);
        }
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
    _tellSteps();
    _respond(id, {
      'behavior': 'allow',
      'updatedInput': item.kind == ToolKind.question
          ? {...input, 'answers': item.answers}
          : input,
      // The work after a plan begins with questions, whatever came before.
      if (item.kind == ToolKind.plan)
        'updatedPermissions': [
          {
            'type': 'setMode',
            'mode': ClaudeMode.ask.id,
            'destination': 'session',
          },
        ],
    });
    if (item.kind == ToolKind.plan) _modeIs(ClaudeMode.ask.id);
    notifyListeners();
  }

  /// What could be allowed for the rest of the chat, along with this request.
  ({String key, String label})? _ruleFor(
      String tool, Map<String, dynamic> input) {
    switch (tool) {
      case 'WebSearch':
        return (key: 'search', label: 'Allow web searches in this chat');
      case 'WebFetch':
        final url = Uri.tryParse('${input['url']}');
        if (url == null || url.host.isEmpty || url.userInfo.isNotEmpty) {
          return null;
        }
        return (
          key: 'site ${url.host.toLowerCase()}',
          label: 'Allow pages of ${url.host} in this chat'
        );
      case 'Read' || 'Grep' || 'Glob':
        final path = (input['file_path'] ?? input['path'])?.toString() ?? '';
        if (!p.isAbsolute(path)) return null;
        // A pattern can name another place than the folder.
        final pattern = tool == 'Glob' ? '${input['pattern']}' : '';
        if (pattern.contains('..') ||
            pattern.contains(':') ||
            pattern.startsWith(RegExp(r'[\\/~]'))) {
          return null;
        }
        final String folder;
        try {
          final isFolder = Directory(path).existsSync();
          final real = p.normalize((isFolder ? Directory(path) : File(path))
              .resolveSymbolicLinksSync());
          folder = isFolder ? real : p.dirname(real);
          // Such files are where passwords and keys are kept.
          if (p.split(real).any(
              (s) => s.startsWith('.') || s.toLowerCase() == 'appdata')) {
            return null;
          }
        } on FileSystemException {
          return null;
        }
        final home = Platform
            .environment[Platform.isWindows ? 'USERPROFILE' : 'HOME'];
        if (p.equals(folder, p.dirname(folder)) ||
            home != null &&
                (p.equals(folder, home) || p.isWithin(folder, home))) {
          return null; // That would be nearly everything.
        }
        return (key: 'in $folder', label: 'Allow reading $folder in this chat');
      default:
        return null;
    }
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
        _tellSteps();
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

  @override
  Map<String, dynamic> export() => {
        'model': _model,
        if ((sessionIdOf(sessionId), _at) case (final id?, final at?)) ...{
          'session': id,
          'at': at,
        },
        'items': [
          for (final i in _itemsAsJson()) {...i}..remove('unasked'),
        ],
      };

  List<Map<String, dynamic>> _itemsAsJson() => [
        for (final i in items)
          if (i is! AssistantItem || '${i.text}${i.reasoning}'.isNotEmpty)
            switch (i) {
              UserItem() => {
                  'type': 'user',
                  'text': i.text,
                  if (i.images.isNotEmpty)
                    'images': [for (final x in i.images) x.name],
                },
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
      ];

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
              'at': ?_at,
              if (_opened) 'opened': true,
              'mode': _mode.name,
              'items': _itemsAsJson(),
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
      _at = sessionIdOf(j['at']);
      _opened = j['opened'] == true;
      _mode = ClaudeMode.values
              .where((m) => m.name == j['mode'])
              .firstOrNull ??
          ClaudeMode.ask;
      for (final i in j['items'] as List) {
        final text = i['text']?.toString() ?? '';
        switch (i['type']) {
          case 'user':
            items.add(UserItem(text, loadImages(f, i['images'])));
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
