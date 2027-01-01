import 'dart:async';

import 'package:flutter/foundation.dart';

import 'activity.dart';
import 'background.dart';
import 'images.dart';
import 'memory.dart';
import 'tools.dart';
import 'workspace.dart';

sealed class ChatItem {}

class UserItem extends ChatItem {
  UserItem(this.text, [this.images = const []]);
  final String text;
  final List<ChatImage> images;
}

class AssistantItem extends ChatItem {
  String text = '';
  String reasoning = '';
  bool streaming = true;
}

class NoticeItem extends ChatItem {
  NoticeItem(this.text, {this.error = false, this.canContinue = false});
  final String text;
  final bool error;
  final bool canContinue;
}

enum ToolStatus { waiting, running, done, failed, declined }

/// [listed] is once, and the command goes on the list of build commands.
enum Approval { once, always, listed, declined }

enum ToolKind { edit, command, question, database, plan, other }

/// Something the model asks the user, with answers to pick from.
class Question {
  Question(this.text, this.options, {this.multiple = false});
  final String text;
  final List<({String label, String description})> options;
  final bool multiple;
}

class ToolItem extends ChatItem {
  ToolItem(this.name, this.args, {this.title, ToolKind? kind})
      : kind = kind ??
            switch (name) {
              'edit_file' || 'write_file' => ToolKind.edit,
              'run_command' ||
              'start_command' ||
              'send_input' =>
                ToolKind.command,
              'list_databases' ||
              'describe_database' ||
              'query_database' =>
                ToolKind.database,
              _ => ToolKind.other,
            };
  final String name;
  final Map<String, dynamic> args;
  final ToolKind kind;

  /// Shown instead of a title made from [name] and [args].
  String? title;
  ToolStatus status = ToolStatus.running;
  String result = '';

  /// Shown in full on the card before the result: where a query runs, and its
  /// SQL.
  String details = '';

  /// What is happening inside a step that takes long.
  String progress = '';
  FileChange? change;

  /// Whether "stop asking" can be offered for this step.
  bool canAlways = true;

  /// What the button for that says, if it is not the usual text.
  String? alwaysLabel;
  bool undone = false;

  /// It changes the memory, not a file of the project.
  bool memory = false;

  /// It was on the list of build commands, so the user was not asked.
  bool unasked = false;

  /// What would go on the list of build commands. Null if that is not offered.
  String? listLine;

  /// Said on the card about what happened to it.
  String note = '';
  List<Question> questions = const [];

  /// The user's answers, by question text.
  Map<String, String> answers = {};
  Completer<Approval>? approval;
}

/// Why a chat cannot start yet, and what the user can do about it.
class ChatBlock {
  ChatBlock(this.text, {this.copy, required this.action, required this.onAction});
  final String text;

  /// A command or address to copy.
  final String? copy;
  final String action;
  final Future<void> Function() onAction;
}

/// One chat tab, whichever model answers in it.
abstract class ChatSession extends ChangeNotifier {
  Workspace get workspace;
  List<ChatItem> get items;
  bool get busy;

  /// What it is doing, while it is busy.
  final Activity work = Activity();

  /// Called after files may have changed on disk.
  VoidCallback? onFilesChanged;

  /// What goes in the file of a saved chat, apart from pictures.
  Map<String, dynamic> export() => const {};

  /// Shown while the chat is empty, and under the message box.
  String get hint;
  String get status;

  /// "local" or "claude", as saved in the list of tabs.
  String get kind;
  String get emptyTitle;
  bool canUndo(ToolItem item) => false;
  ChatBlock? get block => null;

  /// What this chat has started and still runs beside it.
  List<BackgroundCommand> get running => const [];

  /// Finds out whether the chat can be used, when its tab is first shown.
  Future<void> prepare() async {}
  Future<void> send(String text, {List<ChatImage> images = const []});

  /// Whether pictures can go with a message, and what to say if not.
  bool get takesImages => false;
  String get noImages => 'This chat does not take images.';

  /// Carries on after an error or a pause, without a new message.
  Future<void> resume();
  void stop();
  String? undo(ToolItem item) => 'This change cannot be undone here.';

  bool get waiting =>
      items.any((i) => i is ToolItem && i.status == ToolStatus.waiting);

  String get title {
    for (final i in items) {
      if (i is! UserItem) continue;
      final line = i.text.trim().split('\n').first.trim();
      if (line.isEmpty) return 'Image';
      return line.length > 40 ? '${line.substring(0, 40).trim()}…' : line;
    }
    return emptyTitle;
  }

  /// Whether the user's latest message asks for a change to the memory.
  @protected
  bool get memoryAskedFor =>
      Memory.askedFor(items.whereType<UserItem>().lastOrNull?.text ?? '');

  void answer(ToolItem item, Approval approval) {
    work.seen();
    final a = item.approval;
    if (a != null && !a.isCompleted) a.complete(approval);
  }

  /// Declines everything that waits for the user.
  @protected
  void declineAll() {
    for (final i in items) {
      if (i is ToolItem) answer(i, Approval.declined);
    }
  }

  /// True once the tab is gone: nothing may be saved or shown after that.
  bool get closed => _closed;
  bool _closed = false;

  /// Ends all work for good.
  @mustCallSuper
  void close() {
    stop();
    _closed = true;
  }

  @override
  void notifyListeners() {
    if (!_closed) super.notifyListeners();
  }
}
