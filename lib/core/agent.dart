import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'activity.dart';
import 'background.dart';
import 'build_commands.dart';
import 'chat.dart';
import 'command.dart';
import 'context_window.dart';
import 'db/database.dart';
import 'db/db_tools.dart';
import 'images.dart';
import 'lm_client.dart';
import 'memory.dart';
import 'settings.dart';
import 'text_calls.dart';
import 'tools.dart';
import 'workspace.dart';

export 'chat.dart';

/// Splits `<think>` text out of a reply, for servers that leave it inline.
(String reasoning, String text) splitThinking(String raw) {
  final t = raw.trimLeft();
  if (!t.startsWith('<think>')) return ('', raw);
  final end = t.indexOf('</think>');
  if (end < 0) return (t.substring(7), '');
  return (t.substring(7, end).trim(), t.substring(end + 8).trimLeft());
}

/// Runs the conversation: asks the model, carries out its tool calls after
/// any approval they need, and repeats until the model answers without one.
class Agent extends ChatSession {
  Agent({
    required this.workspace,
    required this.settings,
    required this.client,
    required this.model,
    this.saveFile,
    this.memory,
    this.databases,
  }) {
    background.addListener(notifyListeners);
    _restore();
  }

  final background = BackgroundCommands();
  @override
  List<BackgroundCommand> get running => background.running;

  @override
  void close() {
    super.close();
    background.close();
  }

  @override
  final Workspace workspace;
  final Settings settings;
  final LmClient Function() client;

  /// The selected model, or null when the list is not available.
  final LmModel? Function() model;

  /// Where this folder's conversation is kept between runs.
  final File? saveFile;

  final Memory? memory;
  final Databases? databases;
  bool get _hasDatabases =>
      databases?.allowed(claude: false).isNotEmpty ?? false;
  List<Map<String, dynamic>> get _tools => [
        ...toolSpecs,
        ...commandSpecs(folders: workspace.added.isNotEmpty),
        if (memory != null) ...memorySpecs,
        if (_hasDatabases) ...databaseSpecs,
      ];

  static const maxSteps = 40;

  final List<Message> history = [];
  @override
  final List<ChatItem> items = [];
  final Set<String> _allowedCommands = {};
  @override
  bool busy = false;
  int? lastPromptTokens;
  Completer<void> _cancel = Completer<void>();
  DateTime _lastPaint = DateTime(0);

  int get contextLength => model()?.contextLength ?? settings.contextLength;

  @override
  String get kind => 'local';
  @override
  String get emptyTitle => 'New chat';
  @override
  bool canUndo(ToolItem item) => true;
  @override
  String get hint => 'Ask about the code in ${workspace.name}, or say '
      'what to change.';
  @override
  String get status => lastPromptTokens == null
      ? 'Context: $contextLength tokens'
      : 'Context: $lastPromptTokens of $contextLength tokens used';

  @override
  bool get takesImages => model()?.vision ?? false;
  @override
  String get noImages => 'This model cannot look at images, as far as LM Studio '
      'says. Choose one with vision, or a Claude chat.';

  @override
  Future<void> send(String text, {List<ChatImage> images = const []}) async {
    if (busy || (text.trim().isEmpty && images.isEmpty)) return;
    if (images.isNotEmpty && !takesImages) {
      items.add(NoticeItem(noImages, error: true));
      return notifyListeners();
    }
    saveImages(saveFile, images);
    history.add({
      'role': 'user',
      'content': text.trim(),
      if (images.isNotEmpty) 'images': [for (final i in images) i.name],
    });
    items.add(UserItem(text.trim(), images));
    await _run();
  }

  /// Puts pictures in the form that the server takes. Only the last few are
  /// sent again each time, because every one needs much of the context.
  static const _imagesSent = 4, _imageTokens = 1500;
  List<Message> _withImages(List<Message> messages) {
    final all = {
      for (final i in items)
        if (i is UserItem)
          for (final image in i.images) image.name: image,
    };
    var left = takesImages ? _imagesSent : 0;
    final out = <Message>[];
    for (final m in messages.reversed) {
      final names = m['images'];
      if (names is! List) {
        out.add(m);
        continue;
      }
      final shown = <ChatImage>[];
      for (final n in names) {
        if (all[n] case final image? when left > 0) {
          shown.add(image);
          left--;
        }
      }
      final missing = names.length - shown.length;
      out.add({
        'role': m['role'],
        'content': [
          {
            'type': 'text',
            'text': [
              if ('${m['content']}'.isNotEmpty) m['content'],
              if (missing > 0)
                '[$missing image${missing == 1 ? '' : 's'} left out here]',
            ].join('\n'),
          },
          for (final i in shown)
            {
              'type': 'image_url',
              'image_url': {'url': 'data:${i.mime};base64,${base64Encode(i.bytes)}'},
            },
        ],
      });
    }
    return out.reversed.toList();
  }

  @override
  Future<void> resume() async {
    if (busy || history.isEmpty) return;
    if (history.last['role'] == 'assistant') {
      history.add({'role': 'user', 'content': 'Continue.'});
    }
    await _run();
  }

  @override
  void stop() {
    if (!busy || _cancel.isCompleted) return;
    _cancel.complete();
    work.now('Stopping');
    declineAll();
  }

  /// Puts a file back as it was before a change, if nothing touched it since.
  /// Returns a message when it cannot.
  @override
  String? undo(ToolItem item) {
    final c = item.change;
    if (busy || c == null || item.status != ToolStatus.done || item.undone) {
      return 'This change cannot be undone right now.';
    }
    try {
      if (item.memory) {
        final problem = memory!.undo(c.before, c.after);
        if (problem != null) return problem;
        return _undone(item, 'your change to the memory');
      }
      final now = workspace.readIfExists(c.path);
      if (now == null || now.text != c.after) {
        return '${c.path} has changed since then, so it was left alone.';
      }
      if (c.before == null) {
        File(workspace.resolve(c.path, forWrite: true)).deleteSync();
      } else {
        workspace.writeText(c.path, c.before!.text, like: c.before);
      }
    } on ToolError catch (e) {
      return e.message;
    } on FileSystemException catch (e) {
      return e.message;
    }
    return _undone(item, 'your change to ${c.path}');
  }

  String? _undone(ToolItem item, String what) {
    item.undone = true;
    history.add({'role': 'user', 'content': '[I undid $what.]'});
    _save();
    onFilesChanged?.call();
    notifyListeners();
    return null;
  }

  Future<void> _run() async {
    busy = true;
    work.begin('Reading your message');
    _cancel = Completer<void>();
    notifyListeners();
    try {
      for (var step = 0; ; step++) {
        if (step >= maxSteps) {
          items.add(NoticeItem(
              'Paused after $maxSteps steps. Continue if it is on track.',
              canContinue: true));
          return;
        }
        final reply = await _ask();
        if (_cancel.isCompleted) {
          items.add(NoticeItem('Stopped.'));
          return;
        }
        if (reply.toolCalls.isEmpty) {
          if (reply.finishReason == 'length') {
            items.add(NoticeItem(
                'The reply was cut off because the context is full. Load the '
                'model with a longer context, or start a new chat.',
                error: true));
          } else if (reply.content.trim().isEmpty) {
            items.add(NoticeItem('The model sent an empty reply.',
                error: true, canContinue: true));
          }
          return;
        }
        for (final call in reply.toolCalls) {
          final result = _cancel.isCompleted
              ? 'Not run: the user stopped the work.'
              : await _execute(call);
          // Every call needs a result, even after Stop.
          history.add({
            'role': 'tool',
            'tool_call_id': call.id,
            'content': result,
          });
        }
        _save();
        if (_cancel.isCompleted) {
          items.add(NoticeItem('Stopped.'));
          return;
        }
      }
    } on LmException catch (e) {
      items.add(NoticeItem(e.message, error: true, canContinue: true));
    } catch (e) {
      items.add(NoticeItem('Something went wrong: $e',
          error: true, canContinue: true));
    } finally {
      busy = false;
      work.end();
      _save();
      notifyListeners();
    }
  }

  Future<ChatResult> _ask() async {
    final item = AssistantItem();
    items.add(item);
    final reading = model()?.loaded == false
        ? 'Waiting for the model, which was not loaded'
        : history.last['role'] == 'tool'
            ? 'Reading the result'
            : 'Reading your message';
    work.now(reading);
    notifyListeners();
    var looked = DateTime(0);

    /// The newest part of the reply says what the model is at.
    void tell(ChatResult r) {
      work.seen();
      final now = DateTime.now();
      if (_cancel.isCompleted || now.difference(looked).inMilliseconds < 250) {
        return;
      }
      if (r.toolCalls.lastOrNull case final call?) {
        final (doing, amount) = writing(call.name, call.arguments, (p) => p);
        work.now(doing, amount: amount);
      } else if (item.text.trim().isNotEmpty) {
        work.now('Writing the answer');
      } else if (item.reasoning.isNotEmpty) {
        work.now('Thinking');
      } else {
        return;
      }
      looked = now;
    }

    void show(ChatResult r) {
      final (inline, text) = splitThinking(r.content);
      item.text = text;
      item.reasoning = r.reasoning + inline;
    }

    try {
      final system = {'role': 'system', 'content': _systemPrompt()};
      final reserve = (contextLength ~/ 4).clamp(1024, 16384);
      final images = history.fold(
          0, (n, m) => n + ((m['images'] as List?)?.length ?? 0));
      final budget = contextLength -
          reserve -
          (takesImages ? images.clamp(0, _imagesSent) * _imageTokens : 0) -
          estimateTokens(system) -
          estimateTokens(_tools);
      if (budget < 1000) {
        throw LmException(
            'The model is loaded with a context of only $contextLength tokens, '
            'which is too small for coding. Load it with 16384 or more.');
      }
      final m = model();
      final effort = settings.reasoning;
      final r = await client().chat(
        model: m?.id ?? settings.model,
        messages: [system, ..._withImages(fitHistory(history, budget))],
        tools: _tools,
        temperature: settings.temperature,
        reasoningEffort:
            effort.isNotEmpty && (m?.reasoningOptions.contains(effort) ?? false)
                ? effort
                : null,
        cancel: _cancel.future,
        onQuiet: (there) =>
            work.alive = there ? 'still connected' : 'no connection',
        onUpdate: (r) {
          show(r);
          tell(r);
          final now = DateTime.now();
          if (now.difference(_lastPaint).inMilliseconds >= 60) {
            _lastPaint = now;
            notifyListeners();
          }
        },
      );
      show(r);
      lastPromptTokens = r.promptTokens ?? lastPromptTokens;
      final stopped = r.finishReason == 'cancelled';
      if (r.finishReason == 'length' && r.toolCalls.isNotEmpty) {
        // The last call is cut short, so running it could do damage.
        r.toolCalls = [];
      }
      if (r.toolCalls.isEmpty && !stopped && r.finishReason != 'length') {
        final (text, calls) = splitTextCalls(item.text);
        item.text = text;
        r.toolCalls = calls;
      }
      if (item.text.isNotEmpty || (r.toolCalls.isNotEmpty && !stopped)) {
        history.add({
          'role': 'assistant',
          'content': item.text,
          if (r.toolCalls.isNotEmpty && !stopped)
            'tool_calls': [
              for (final c in r.toolCalls)
                {
                  ...c.toJson(),
                  'function': {
                    'name': c.name,
                    'arguments': _validJson(c.arguments),
                  },
                },
            ],
        });
      }
      return r;
    } finally {
      item.streaming = false;
      if (item.text.isEmpty && item.reasoning.isEmpty) items.remove(item);
      notifyListeners();
    }
  }

  /// Chat templates can fail on broken JSON, so it is not sent back.
  static String _validJson(String raw) {
    try {
      if (jsonDecode(raw) is Map) return raw;
    } on FormatException {
      // Replaced below.
    }
    return '{}';
  }

  Future<String> _execute(ToolCall call) async {
    Map<String, dynamic> args;
    try {
      args = parseArguments(call.arguments);
    } on ToolError catch (e) {
      items.add(ToolItem(call.name, {})
        ..status = ToolStatus.failed
        ..result = e.message);
      return 'Error: ${e.message}';
    }
    final item = ToolItem(call.name, args);
    items.add(item);
    work.now(toolDoing(item));
    notifyListeners();
    try {
      item.result = await _perform(item);
      if (item.status == ToolStatus.running) item.status = ToolStatus.done;
      return item.result;
    } on ToolError catch (e) {
      item.status = ToolStatus.failed;
      item.result = e.message;
    } on FileSystemException catch (e) {
      item.status = ToolStatus.failed;
      item.result = '${e.message} ${e.osError?.message ?? ''}'.trim();
    } finally {
      notifyListeners();
    }
    return 'Error: ${item.result}';
  }

  Future<String> _perform(ToolItem item) async {
    final a = item.args;
    switch (item.name) {
      case 'list_files':
        return workspace.listFiles(a['path']?.toString() ?? '.',
            (intArg(a, 'depth') ?? 2).clamp(1, 6));
      case 'read_file':
        return workspace.readNumbered(stringArg(a, 'path'),
            intArg(a, 'start_line'), intArg(a, 'end_line'));
      case 'search_text':
        return workspace.search(stringArg(a, 'query'),
            regex: boolArg(a, 'regex'), path: a['path']?.toString());
      case 'edit_file' || 'write_file':
        final change = planChange(workspace, item.name, a);
        item.change = change;
        if (memory?.isAt(workspace.resolve(change.path)) ?? false) {
          throw ToolError('Use save_memory or edit_memory for that file.');
        }
        if (!settings.autoApproveEdits) {
          final ok = await _approve(item);
          if (ok == Approval.declined) return _declined(item);
          if (ok == Approval.always) await settings.set('autoEdits', true);
        }
        // The file may have been saved by someone else during the approval.
        final now = workspace.readIfExists(change.path);
        if (now?.text != change.before?.text) {
          throw ToolError('"${change.path}" changed in the meantime. '
              'Read it again.');
        }
        workspace.writeText(change.path, change.after, like: change.before);
        onFilesChanged?.call();
        return change.before == null
            ? 'Created ${change.path}.'
            : 'Updated ${change.path}.';
      case 'save_memory' when memory != null:
        return _remember(
            item, (now) => Memory.adding(now, stringArg(a, 'text')));
      case 'edit_memory' when memory != null:
        final fresh = a['new_text']?.toString() ?? '';
        return _remember(item,
            (now) => Memory.editing(now, stringArg(a, 'old_text'), fresh));
      case final tool when databases != null && databaseTools.contains(tool):
        final call = DatabaseCall(databases!, item, tool, a,
            claude: false,
            approve: () async => await _approve(item) == Approval.once,
            cancel: _cancel.future);
        return await call.run() ?? _declined(item);
      case 'run_command' || 'start_command':
        final command = stringArg(a, 'command');
        final folder = workspace.resolve(a['folder']?.toString() ?? '.');
        if (!Directory(folder).existsSync()) {
          throw ToolError('There is no folder "${a['folder']}".');
        }
        final elsewhere = !p.equals(folder, workspace.root);
        final start = item.name == 'start_command';
        if (start || elsewhere) {
          item.title = '${start ? 'Start' : 'Run'} $command'
              '${elsewhere ? '   (in ${workspace.relative(folder)})' : ''}';
        }
        final key = '${start ? 'start' : 'run'}\n$folder\n$command';
        final bash = !Platform.isWindows;
        final list = settings.buildCommands;
        if (_allowedCommands.contains(key)) {
          // Allowed earlier in this chat.
        } else if (settings.autoRunBuilds &&
            isBuildCommand(command, list, workspace,
                bash: bash, folder: folder)) {
          item.unasked = true;
          notifyListeners();
        } else {
          item.listLine = buildLineFor(command, list, workspace,
              bash: bash, folder: folder);
          final ok = await _approve(item);
          if (ok == Approval.declined) return _declined(item);
          if (ok == Approval.always) _allowedCommands.add(key);
          if (ok == Approval.listed && item.listLine != null) {
            item.note = await settings.addBuildCommand(item.listLine!);
          }
        }
        // Its end would be known at once.
        work.now(toolDoing(item), alive: 'still running');
        if (start) {
          final c = await background.start(command, folder);
          return c.read(const Duration(seconds: 5), _cancel.future);
        }
        final out = await runCommand(command, folder,
            timeout: timeLimit(command, settings.buildMinutes),
            cancel: _cancel.future,
            onOutput: work.output);
        onFilesChanged?.call();
        return out;
      case 'read_output':
        final c = background.find(intArg(a, 'id'));
        item.title = 'Read the output of ${c.command}';
        work.now(toolDoing(item));
        final out = await c.read(
            Duration(seconds: (intArg(a, 'wait_seconds') ?? 5).clamp(0, 60)),
            _cancel.future);
        onFilesChanged?.call();
        return out;
      case 'send_input':
        final c = background.find(intArg(a, 'id'));
        final text = stringArg(a, 'text');
        item
          ..title = 'Send "${_visible(text)}" to ${c.command}'
          ..canAlways = false;
        final key = c.isFlutterKey(text.trim());
        if (!key && await _approve(item) == Approval.declined) {
          return _declined(item);
        }
        await c.send(key || c.isFlutterRun ? text.trim() : '$text\n');
        return c.read(const Duration(seconds: 5), _cancel.future);
      case 'stop_command':
        final c = background.find(intArg(a, 'id'));
        item.title = 'Stop ${c.command}';
        await c.stop();
        return c.read(Duration.zero, _cancel.future);
      default:
        throw ToolError('There is no tool called "${item.name}".');
    }
  }

  /// Line ends and control codes must not hide in a question.
  static String _visible(String s) => s.replaceAllMapped(
      RegExp('[\x00-\x1f\x7f-\x9f]'),
      (m) => switch (m[0]) {
            '\n' => r'\n',
            '\r' => r'\r',
            '\t' => r'\t',
            final c => '\\x${c!.codeUnitAt(0).toRadixString(16).padLeft(2, '0')}',
          });

  Future<String> _remember(
      ToolItem item, String? Function(String? now) plan) async {
    final m = memory!;
    item.memory = true;
    item.canAlways = false;
    final before = m.load();
    final after = plan(before?.text);
    if (after == null) return 'That is in the memory already.';
    item.change = FileChange('memory', before, after);
    item.title = Memory.describe(before?.text, after);
    if (!memoryAskedFor && await _approve(item) == Approval.declined) {
      return _declined(item);
    }
    // Done again on what the file holds now, in case it changed meanwhile.
    final done = m.change(plan);
    if (done == null) return 'That is in the memory already.';
    item.change = FileChange('memory', done.$1, done.$2);
    return 'The memory was saved.';
  }

  Future<Approval> _approve(ToolItem item) async {
    item.approval = Completer<Approval>();
    item.status = ToolStatus.waiting;
    notifyListeners();
    final result = await item.approval!.future;
    item.status = ToolStatus.running;
    if (!_cancel.isCompleted) work.now(toolDoing(item));
    notifyListeners();
    return result;
  }

  String _declined(ToolItem item) {
    item.status = ToolStatus.declined;
    return 'The user declined this. Do not try it again; ask what they want '
        'instead.';
  }

  String _systemPrompt() {
    final shell = Platform.isWindows
        ? 'Windows PowerShell 5.1 (join commands with ";", not "&&")'
        : 'sh';
    final b = StringBuffer()
      ..writeln('You are a coding assistant working in the project folder '
          '"${workspace.name}" on ${Platform.operatingSystem}.')
      ..writeln('Use the tools to look at the real files before you answer or '
          'change anything. Never guess what a file contains.')
      ..writeln('Paths are relative to the project folder. Commands run in '
          '$shell.')
      ..write(workspace.added.isEmpty
          ? ''
          : 'The project has more folders. Their paths start with their name: '
              '${workspace.added.keys.map((n) => '"$n:/"').join(', ')}.\n')
      ..writeln('Make the smallest change that does what was asked, in the '
          'style of the existing code. Use edit_file for changes and '
          'write_file for new files.')
      ..writeln('The user sees every file change and command, and may decline '
          'it. After a change, check it by running the project\'s tests or '
          'build when there is a quick way to.')
      ..writeln('When you finish, say briefly what you changed and anything '
          'that did not work. Do not claim something works unless you ran it.');
    if (memory != null) {
      b
        ..writeln('\nYou have a memory that every chat on this PC shares. Change '
            'it only when the user asks, with save_memory and edit_memory, '
            'not with other tools.')
        ..writeln(
            Memory.notes(memory!.text, Memory.limitFor(contextLength)));
    }
    if (_hasDatabases) b.writeln('\n$databaseNote');
    if (databases?.anyFor(claude: false) ?? false) {
      b.writeln(databases!.describeChoice(claude: false));
    }
    for (final name in ['AGENTS.md', 'CLAUDE.md']) {
      try {
        final f = workspace.readIfExists(name);
        if (f == null) continue;
        final t = f.text;
        b.writeln('\nProject instructions from $name:\n'
            '${t.length > 6000 ? t.substring(0, 6000) : t}');
        break;
      } on ToolError {
        continue;
      }
    }
    return b.toString();
  }

  @override
  Map<String, dynamic> export() =>
      {'model': model()?.id ?? settings.model, 'messages': history};

  void _save() {
    final f = saveFile;
    if (f == null || closed) return;
    try {
      f.parent.createSync(recursive: true);
      // Written beside and renamed, so a crash cannot leave half a file.
      final tmp = File('${f.path}.tmp')
        ..writeAsStringSync(
            jsonEncode({'folder': workspace.root, 'messages': history}),
            flush: true);
      tmp.renameSync(f.path);
    } on FileSystemException catch (e) {
      debugPrint('Could not save the chat: $e');
    }
  }

  void _restore() {
    final f = saveFile;
    if (f == null || !f.existsSync()) return;
    try {
      final j = jsonDecode(f.readAsStringSync()) as Map;
      for (final m in j['messages'] as List) {
        history.add((m as Map).cast<String, dynamic>());
      }
      // A crash during a tool leaves calls without results: drop that step.
      final cut = history.lastIndexWhere((m) => m['tool_calls'] != null);
      if (cut >= 0) {
        final wanted = (history[cut]['tool_calls'] as List).length;
        final got =
            history.skip(cut + 1).takeWhile((m) => m['role'] == 'tool').length;
        if (got < wanted) history.removeRange(cut, history.length);
      }
      final open = <String, ToolItem>{};
      for (final m in history) {
        final text = m['content']?.toString() ?? '';
        switch (m['role']) {
          case 'user':
            items.add(UserItem(text, loadImages(f, m['images'])));
          case 'assistant':
            if (text.isNotEmpty) {
              items.add(AssistantItem()
                ..text = text
                ..streaming = false);
            }
            for (final c in (m['tool_calls'] as List?) ?? const []) {
              final fn = c['function'] as Map;
              final item = ToolItem(fn['name'].toString(),
                  parseArguments(fn['arguments'].toString()))
                ..status = ToolStatus.done;
              open[c['id'].toString()] = item;
              items.add(item);
            }
          case 'tool':
            final item = open[m['tool_call_id']];
            if (item == null) continue;
            item.result = text;
            if (text.startsWith('Error: ')) item.status = ToolStatus.failed;
            if (text.startsWith('The user declined')) {
              item.status = ToolStatus.declined;
            }
        }
      }
    } catch (e) {
      debugPrint('Could not read the saved chat: $e');
      history.clear();
      items.clear();
    }
  }
}
