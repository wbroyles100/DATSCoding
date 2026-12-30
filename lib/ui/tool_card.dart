import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../core/chat.dart';
import '../core/db/db_tools.dart';
import '../core/diff.dart';
import '../core/tools.dart';
import 'common.dart';
import 'markdown.dart';
import 'theme.dart';

class ToolCard extends StatefulWidget {
  const ToolCard(this.item, this.chat, {super.key});
  final ToolItem item;
  final ChatSession chat;

  @override
  State<ToolCard> createState() => _ToolCardState();
}

class _ToolCardState extends State<ToolCard> {
  bool _open = false;
  List<DiffLine>? _diff;
  FileChange? _shown;

  String get _title {
    final i = widget.item;
    if (i.title != null) return i.title!;
    final path = i.args['path'] ?? '.';
    return switch (i.name) {
      'list_files' => 'List $path',
      'read_file' => 'Read $path',
      'search_text' => 'Search for "${i.args['query']}"',
      'edit_file' => 'Edit $path',
      'write_file' => i.change != null && i.change!.before == null
          ? 'Create $path'
          : 'Write $path',
      'run_command' => 'Run ${i.args['command']}',
      'list_databases' => 'List databases',
      'describe_database' => 'Look at ${i.args['table'] ?? 'the tables'} in '
          '${i.args['connection'] ?? 'the database'}',
      'query_database' =>
        queryTitle(i.args['connection'], '${i.args['sql']}'),
      _ => i.name,
    };
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final chat = widget.chat;
    final scheme = Theme.of(context).colorScheme;
    final small = TextStyle(color: scheme.outline, fontSize: 12);
    final waiting = item.status == ToolStatus.waiting;
    final open = _open || waiting;
    final change = item.change;
    if (open && change != null && _shown != change) {
      _shown = change;
      _diff = diffLines(change.before?.text ?? '', change.after);
    }
    final (icon, color) = switch (item.status) {
      ToolStatus.waiting => (Icons.front_hand_outlined, scheme.primary),
      ToolStatus.running => (Icons.more_horiz, scheme.outline),
      ToolStatus.done => (Icons.check, scheme.outline),
      ToolStatus.failed => (Icons.error_outline, scheme.error),
      ToolStatus.declined => (Icons.block, scheme.outline),
    };
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 3),
      decoration: BoxDecoration(
        border: Border.all(
            color: waiting ? scheme.primary : scheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Shade.card(
          borderRadius: BorderRadius.circular(7),
          child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(children: [
                Icon(icon, size: 16, color: color),
                const SizedBox(width: 8),
                Expanded(
                    child: Text(_title,
                        maxLines:
                            open && item.kind != ToolKind.database ? 12 : 1,
                        overflow: TextOverflow.ellipsis,
                        style: mono.copyWith(fontSize: 12.5))),
                if (item.unasked)
                  Text('ran without asking',
                      style: TextStyle(color: scheme.outline, fontSize: 12)),
                if (item.undone)
                  Text('Undone', style: TextStyle(color: scheme.outline)),
                if (item.progress.isNotEmpty && !waiting)
                  Flexible(
                      child: Text(item.progress,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: scheme.outline, fontSize: 12))),
                if (chat.canUndo(item) &&
                    change != null &&
                    item.status == ToolStatus.done &&
                    !item.undone &&
                    !chat.busy)
                  TextButton(
                      onPressed: () => showMessage(context, chat.undo(item)),
                      child: const Text('Undo')),
              ]),
            ),
          ),
          if (open && _diff != null) _diffView(context, _diff!),
          if (open &&
              change == null &&
              item.kind == ToolKind.other &&
              item.title != null &&
              item.args.isNotEmpty)
            _text(const JsonEncoder.withIndent('  ').convert(item.args)),
          if (open && '${item.details}${item.args['sql'] ?? ''}'.isNotEmpty)
            _text(
                item.details.isNotEmpty
                    ? item.details
                    : showHidden(item.args['sql']?.toString() ?? ''),
                bar: true),
          if (waiting && item.kind == ToolKind.database)
            Padding(
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 4),
                child: Text(
                    'This may change data. ${_lines(item.details)}',
                    style: small)),
          if (waiting && item.kind == ToolKind.plan)
            Container(
                constraints: const BoxConstraints(maxHeight: 420),
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 4),
                child: SingleChildScrollView(
                    child: Markdown('${item.args['plan'] ?? ''}'))),
          if (open && item.result.isNotEmpty) _text(item.result),
          if (waiting && item.kind == ToolKind.question)
            _Questions(item, chat)
          else if (waiting)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 10),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 8,
                  children: [
                    Wrap(spacing: 8, runSpacing: 8, children: [
                FilledButton(
                    onPressed: () => chat.answer(item, Approval.once),
                    child: Text(switch (item.kind) {
                      _ when item.memory => 'Save',
                      ToolKind.edit => 'Apply',
                      ToolKind.command when item.name == 'send_input' => 'Send',
                      ToolKind.command || ToolKind.database => 'Run',
                      ToolKind.plan => 'Start work',
                      _ => 'Allow',
                    })),
                if (item.canAlways) OutlinedButton(
                    onPressed: () => chat.answer(item, Approval.always),
                    child: Text(item.alwaysLabel ??
                        (change != null
                            ? 'Apply, and stop asking for edits'
                            : 'Run, and allow this command in this chat'))),
                if (item.listLine != null)
                  OutlinedButton(
                      onPressed: () => chat.answer(item, Approval.listed),
                      child: const Text('Run, and add to command list')),
                TextButton(
                    onPressed: () => chat.answer(item, Approval.declined),
                    child: Text(item.kind == ToolKind.plan
                        ? 'Keep planning'
                        : 'Decline')),
              ]),
                    if (item.listLine case final line?)
                      Text(
                          line.startsWith('=')
                              ? 'Adds: $line (only this exact command)'
                              : 'Adds: $line (also with more added after it)',
                          style: small),
                  ]),
            ),
          if (item.note.isNotEmpty)
            Padding(
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
                child: Text(item.note, style: small)),
        ],
      )),
    );
  }

  /// So that nobody overlooks SQL below the part that shows.
  static String _lines(String details) {
    final n = '\n'.allMatches(details).length - 3;
    return n > 10 ? 'The SQL has $n lines: scroll to read all of it.' : '';
  }

  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Widget _text(String text, {bool bar = false}) => Container(
        constraints: const BoxConstraints(maxHeight: 280),
        padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
        child: Scrollbar(
          controller: bar ? _scroll : null,
          thumbVisibility: bar,
          child: SingleChildScrollView(
              controller: bar ? _scroll : null,
              child: SelectableText(text, style: mono.copyWith(fontSize: 12))),
        ),
      );

  Widget _diffView(BuildContext context, List<DiffLine> lines) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final green = dark ? const Color(0xFF1E3B2A) : const Color(0xFFDDF4E4);
    final red = dark ? const Color(0xFF47242A) : const Color(0xFFFBE1E3);
    return Container(
      constraints: const BoxConstraints(maxHeight: 360),
      margin: const EdgeInsets.fromLTRB(10, 0, 10, 8),
      child: SelectionArea(
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: lines.length,
          itemBuilder: (context, i) {
            final l = lines[i];
            final (sign, color) = switch (l.kind) {
              DiffKind.added => ('+ ', green),
              DiffKind.removed => ('- ', red),
              DiffKind.same => ('  ', null),
              DiffKind.gap => ('  ', null),
            };
            return Container(
                color: color,
                child: Text('$sign${l.text}',
                    style: mono.copyWith(fontSize: 12)));
          },
        ),
      ),
    );
  }
}

/// Questions with answers to pick from, or to write.
class _Questions extends StatefulWidget {
  const _Questions(this.item, this.chat);
  final ToolItem item;
  final ChatSession chat;
  @override
  State<_Questions> createState() => _QuestionsState();
}

class _QuestionsState extends State<_Questions> {
  late final _picked = [for (final _ in widget.item.questions) <String>{}];
  late final _own = [
    for (final _ in widget.item.questions)
      TextEditingController()..addListener(() => setState(() {})),
  ];

  @override
  void dispose() {
    for (final c in _own) {
      c.dispose();
    }
    super.dispose();
  }

  String _answer(int i) {
    final own = _own[i].text.trim();
    return [..._picked[i], if (own.isNotEmpty) own].join(', ');
  }

  void _pick(int i, Question q, String label) => setState(() {
        if (_picked[i].remove(label)) return;
        if (!q.multiple) {
          _picked[i].clear();
          _own[i].clear();
        }
        _picked[i].add(label);
      });

  @override
  Widget build(BuildContext context) {
    final questions = widget.item.questions;
    final small = Theme.of(context).textTheme.bodySmall;
    final ready = [
      for (final (i, _) in questions.indexed) _answer(i).isNotEmpty,
    ].every((x) => x);
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            for (final (i, q) in questions.indexed) ...[
              Text(q.multiple ? '${q.text} (pick any)' : q.text),
              for (final o in q.options)
                Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                  Flexible(
                    child: ChoiceChip(
                        label: Text(o.label),
                        selected: _picked[i].contains(o.label),
                        onSelected: (_) => _pick(i, q, o.label)),
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: Text(o.description, style: small)),
                ]),
              TextField(
                controller: _own[i],
                onChanged: (v) {
                  if (!q.multiple && v.trim().isNotEmpty) {
                    setState(_picked[i].clear);
                  }
                },
                decoration: const InputDecoration(
                    isDense: true,
                    border: OutlineInputBorder(),
                    hintText: 'Or write your own answer'),
              ),
            ],
            Wrap(spacing: 8, children: [
              FilledButton(
                  onPressed: !ready
                      ? null
                      : () {
                          widget.item.answers = {
                            for (final (i, q) in questions.indexed)
                              q.text: _answer(i),
                          };
                          widget.chat.answer(widget.item, Approval.once);
                        },
                  child: const Text('Answer')),
              TextButton(
                  onPressed: () =>
                      widget.chat.answer(widget.item, Approval.declined),
                  child: const Text('Decline')),
            ]),
          ]),
    );
  }
}
