import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../core/chat.dart';
import 'common.dart';
import 'database_picker.dart';
import 'tool_card.dart';

class ChatPane extends StatefulWidget {
  const ChatPane(this.state, this.chat, {this.active = true, super.key});
  final AppState state;
  final ChatSession chat;

  /// Whether this is the tab in front.
  final bool active;

  @override
  State<ChatPane> createState() => _ChatPaneState();
}

class _ChatPaneState extends State<ChatPane> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  late final FocusNode _focus = FocusNode(onKeyEvent: _onKey);
  bool _follow = true;
  bool _prepared = false;

  @override
  void initState() {
    super.initState();
    widget.chat.addListener(_changed);
    _scroll.addListener(() {
      if (_scroll.position.userScrollDirection.name == 'forward') {
        _follow = false;
      }
      if (_scroll.position.extentAfter < 40) _follow = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _toEnd());
    if (widget.active) _show();
  }

  @override
  void didUpdateWidget(ChatPane old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) _show();
  }

  void _show() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.active) return;
      _focus.requestFocus();
      if (!_prepared) {
        _prepared = true;
        widget.chat.prepare();
      }
    });
  }

  @override
  void dispose() {
    widget.chat.removeListener(_changed);
    _input.dispose();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    setState(() {});
    if (_follow) WidgetsBinding.instance.addPostFrameCallback((_) => _toEnd());
  }

  /// The list only estimates its length until the last items are laid out, so
  /// it can take a few goes to get there.
  void _toEnd([int tries = 4]) {
    if (!mounted || !_scroll.hasClients) return;
    final end = _scroll.position.maxScrollExtent;
    if (tries < 4 && _scroll.offset >= end) return;
    _scroll.jumpTo(end);
    if (tries > 1) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _toEnd(tries - 1));
    }
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is KeyDownEvent &&
        (e.logicalKey == LogicalKeyboardKey.enter ||
            e.logicalKey == LogicalKeyboardKey.numpadEnter) &&
        !HardwareKeyboard.instance.isShiftPressed &&
        !_input.value.composing.isValid) {
      _send();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _send() {
    if (widget.chat.busy ||
        widget.chat.block != null ||
        _input.text.trim().isEmpty) {
      return;
    }
    _follow = true;
    widget.chat.send(_input.text);
    _input.clear();
  }

  @override
  Widget build(BuildContext context) {
    final chat = widget.chat;
    final scheme = Theme.of(context).colorScheme;
    return Column(children: [
      Expanded(
        child: chat.items.isEmpty
            ? Center(
                child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(chat.hint,
                        textAlign: TextAlign.center,
                        style: TextStyle(color: scheme.onSurfaceVariant))))
            : ListView.builder(
                controller: _scroll,
                padding: const EdgeInsets.all(16),
                itemCount: chat.items.length,
                itemBuilder: (context, i) => _item(context, chat.items[i]),
              ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: Column(children: [
          if (chat.block case final b?) _Block(b),
          TextField(
            controller: _input,
            focusNode: _focus,
            minLines: 1,
            maxLines: 10,
            decoration: InputDecoration(
              hintText: 'Message (Shift+Enter for a new line)',
              border: const OutlineInputBorder(),
              suffixIcon: chat.busy
                  ? IconButton(
                      tooltip: 'Stop',
                      onPressed: chat.stop,
                      icon: const Icon(Icons.stop_circle_outlined))
                  : IconButton(
                      tooltip: 'Send',
                      onPressed: _send,
                      icon: const Icon(Icons.send)),
            ),
          ),
          const SizedBox(height: 4),
          SizedBox(
            width: double.infinity,
            child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 16,
                children: [
                  Text(chat.status,
                      style: Theme.of(context).textTheme.bodySmall),
                  if (widget.state.databases case final databases?)
                    DatabasePicker(databases, claude: chat.kind == 'claude'),
                  Wrap(spacing: 16, children: [
                    _switch('Run build commands without asking', 'autoBuilds',
                        widget.state.settings.autoRunBuilds),
                    _switch('Apply edits without asking', 'autoEdits',
                        widget.state.settings.autoApproveEdits),
                  ]),
                ]),
          ),
        ]),
      ),
    ]);
  }

  Widget _switch(String label, String key, bool value) =>
      Row(mainAxisSize: MainAxisSize.min, children: [
        Flexible(child: Text(label)),
        Switch(
            key: ValueKey(key),
            value: value,
            onChanged: (v) => widget.state.settings.set(key, v)),
      ]);

  Widget _item(BuildContext context, ChatItem item) {
    final scheme = Theme.of(context).colorScheme;
    switch (item) {
      case UserItem():
        return Align(
          alignment: Alignment.centerRight,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 640),
            margin: const EdgeInsets.fromLTRB(48, 10, 0, 10),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
                color: scheme.secondaryContainer,
                borderRadius: BorderRadius.circular(10)),
            child: SelectableText(item.text),
          ),
        );
      case AssistantItem():
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (item.reasoning.isNotEmpty) _Reasoning(item),
                if (item.text.isNotEmpty)
                  MarkdownBody(
                    data: item.text,
                    selectable: true,
                    // Never fetched: replies must not cause network traffic.
                    imageBuilder: (uri, title, alt) =>
                        Text('[image: ${alt ?? uri}]'),
                    styleSheet: MarkdownStyleSheet(
                      code: mono.copyWith(
                          backgroundColor: scheme.surfaceContainerHighest),
                      codeblockDecoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(6)),
                    ),
                  ),
                if (item.streaming &&
                    item.text.isEmpty &&
                    item.reasoning.isEmpty)
                  Text('Waiting for the model…',
                      style: TextStyle(color: scheme.outline)),
              ]),
        );
      case ToolItem():
        return ToolCard(item, widget.chat, key: ObjectKey(item));
      case NoticeItem():
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(children: [
            Expanded(
                child: SelectableText(item.text,
                    style: TextStyle(
                        color: item.error ? scheme.error : scheme.outline))),
            if (item.canContinue &&
                !widget.chat.busy &&
                widget.chat.block == null &&
                identical(item, widget.chat.items.last))
              TextButton(
                  onPressed: widget.chat.resume,
                  child: Text(item.error ? 'Try again' : 'Continue')),
          ]),
        );
    }
  }
}

/// Says what is needed before the chat can go on.
class _Block extends StatelessWidget {
  const _Block(this.block);
  final ChatBlock block;

  @override
  Widget build(BuildContext context) {
    final copy = block.copy;
    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(maxHeight: 260),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          border: Border.all(color: Theme.of(context).colorScheme.primary),
          borderRadius: BorderRadius.circular(8)),
      child: SingleChildScrollView(
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              SelectableText(block.text),
              if (copy != null)
                Row(children: [
                  Flexible(child: SelectableText(copy, style: mono)),
                  IconButton(
                      tooltip: 'Copy',
                      onPressed: () =>
                          Clipboard.setData(ClipboardData(text: copy)),
                      icon: const Icon(Icons.copy, size: 16)),
                ]),
              FilledButton(
                  onPressed: block.onAction, child: Text(block.action)),
            ]),
      ),
    );
  }
}

class _Reasoning extends StatefulWidget {
  const _Reasoning(this.item);
  final AssistantItem item;
  @override
  State<_Reasoning> createState() => _ReasoningState();
}

class _ReasoningState extends State<_Reasoning> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final style = TextStyle(
        color: Theme.of(context).colorScheme.outline, fontSize: 12.5);
    final thinking = item.streaming && item.text.isEmpty;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      InkWell(
        onTap: () => setState(() => _open = !_open),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(_open ? Icons.expand_more : Icons.chevron_right,
              size: 16, color: style.color),
          Text(thinking ? 'Thinking…' : 'Thinking', style: style),
        ]),
      ),
      if (_open)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 0, 8),
          child: SelectableText(item.reasoning.trim(), style: style),
        ),
    ]);
  }
}
