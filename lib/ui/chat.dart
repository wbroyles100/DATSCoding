import 'package:flutter/services.dart';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../core/background.dart';
import '../core/chat.dart';
import '../core/claude_chat.dart';
import '../core/clipboard.dart';
import '../core/images.dart';
import '../core/workspace.dart';
import 'common.dart';
import 'database_picker.dart';
import 'image_view.dart';
import 'markdown.dart';
import 'tool_card.dart';

class ChatPane extends StatefulWidget {
  const ChatPane(this.state, this.chat, {this.active = true, super.key});
  final AppState state;
  final ChatSession chat;

  /// Whether this is the tab in front.
  final bool active;

  @override
  State<ChatPane> createState() => ChatPaneState();
}

class ChatPaneState extends State<ChatPane> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  late final FocusNode _focus = FocusNode(onKeyEvent: _onKey);
  bool _follow = true;
  bool _prepared = false;

  /// Pictures that go with the next message.
  final List<ChatImage> _images = [];

  /// How many are still being made ready.
  int _loading = 0;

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
  void didUpdateWidget(ChatPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) _show();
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
    if (e is KeyDownEvent &&
        e.logicalKey == LogicalKeyboardKey.keyV &&
        HardwareKeyboard.instance.isControlPressed) {
      final images = clipboardImages();
      if (images.isNotEmpty) {
        _add(images);
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  void _send() {
    if (widget.chat.busy ||
        widget.chat.block != null ||
        _loading > 0 ||
        (_input.text.trim().isEmpty && _images.isEmpty)) {
      return;
    }
    // The model can have changed since they were added.
    if (_images.isNotEmpty && !widget.chat.takesImages) {
      return showMessage(context, widget.chat.noImages);
    }
    _follow = true;
    widget.chat.send(_input.text, images: [..._images]);
    _input.clear();
    setState(_images.clear);
  }

  /// Adds files that were dropped on the window.
  void addFiles(List<String> paths) {
    final images = imageFiles(paths);
    if (images.length < paths.length) {
      showMessage(context, 'Only images up to 40 MB can be added to a message.');
    }
    if (images.isNotEmpty) _add(images);
  }

  Future<void> _pickImages() async {
    final files = await openFiles(acceptedTypeGroups: [
      const XTypeGroup(
          label: 'Images',
          extensions: ['png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp']),
    ]);
    if (mounted && files.isNotEmpty) {
      addFiles([for (final f in files) f.path]);
    }
  }

  Future<void> _add(List<Uint8List> all) async {
    final chat = widget.chat;
    if (!chat.takesImages) return showMessage(context, chat.noImages);
    for (final bytes in all) {
      if (_images.length + _loading >= ChatImage.maxPerMessage) {
        return showMessage(context,
            'A message can have at most ${ChatImage.maxPerMessage} images.');
      }
      setState(() => _loading++);
      try {
        final image = await prepareImage(bytes, gif: chat.kind == 'claude');
        if (!mounted) return;
        setState(() => _images.add(image));
      } on ToolError catch (e) {
        if (mounted) showMessage(context, e.message);
      } finally {
        if (mounted) setState(() => _loading--);
      }
    }
    _focus.requestFocus();
  }

  Widget _thumbnail(ChatImage image, {VoidCallback? onRemove}) => Stack(
        alignment: Alignment.topRight,
        children: [
          Tooltip(
            message: 'Show',
            child: InkWell(
              onTap: () => showDialog<void>(
                  context: context,
                  builder: (context) => Dialog(
                          child: Column(children: [
                        Align(
                            alignment: Alignment.centerRight,
                            child: IconButton(
                                tooltip: 'Close',
                                onPressed: () => Navigator.pop(context),
                                icon: const Icon(Icons.close, size: 18))),
                        Expanded(child: ImageView(image.bytes)),
                      ]))),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: Image.memory(image.bytes,
                    height: 72,
                    cacheHeight: 144,
                    fit: BoxFit.contain,
                    gaplessPlayback: true,
                    errorBuilder: (_, _, _) =>
                        const Icon(Icons.broken_image_outlined)),
              ),
            ),
          ),
          if (onRemove != null)
            IconButton.filledTonal(
                tooltip: 'Remove image',
                iconSize: 14,
                padding: EdgeInsets.zero,
                constraints:
                    const BoxConstraints.tightFor(width: 22, height: 22),
                onPressed: onRemove,
                icon: const Icon(Icons.close)),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final chat = widget.chat;
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(builder: (context, box) => Column(children: [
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
      // In a low window this part scrolls, instead of running out of it.
      ConstrainedBox(
        constraints: BoxConstraints(maxHeight: box.maxHeight * 0.85),
        child: SingleChildScrollView(
          reverse: true,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: Column(children: [
          if (chat.block case final b?) _Block(b),
          for (final c in chat.running) _Running(c),
          if (_images.isNotEmpty || _loading > 0)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(spacing: 8, children: [
                  for (final i in _images)
                    _thumbnail(i,
                        onRemove: () => setState(() => _images.remove(i))),
                  if (_loading > 0) const Text('Adding…'),
                ])),
              ),
            ),
          TextField(
            controller: _input,
            focusNode: _focus,
            minLines: 1,
            maxLines: 10,
            decoration: InputDecoration(
              hintText: 'Message (Shift+Enter for a new line)',
              border: const OutlineInputBorder(),
              prefixIcon: chat.takesImages
                  ? IconButton(
                      tooltip: 'Add images (or paste or drop them)',
                      onPressed: _pickImages,
                      icon: const Icon(Icons.image_outlined, size: 20))
                  : null,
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
                  Wrap(spacing: 4, children: [
                    if (chat is ClaudeChat) _ModePicker(chat),
                    if (widget.state.databases case final databases?)
                      DatabasePicker(databases, claude: chat.kind == 'claude'),
                  ]),
                  Wrap(spacing: 16, children: [
                    _switch('Run build commands without asking', 'autoBuilds',
                        widget.state.settings.autoRunBuilds),
                    _switch('Apply edits without asking', 'autoEdits',
                        widget.state.settings.autoApproveEdits),
                  ]),
                ]),
          ),
        ]),
      )),
    ]));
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
            child: item.images.isEmpty
                ? SelectableText(item.text)
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 8,
                    children: [
                        Wrap(spacing: 8, runSpacing: 8, children: [
                          for (final i in item.images) _thumbnail(i),
                        ]),
                        if (item.text.isNotEmpty) SelectableText(item.text),
                      ]),
          ),
        );
      case AssistantItem():
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (item.reasoning.isNotEmpty) _Reasoning(item),
                if (item.text.isNotEmpty) Markdown(item.text),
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

/// How much Claude asks in this chat.
class _ModePicker extends StatelessWidget {
  const _ModePicker(this.chat);
  final ClaudeChat chat;

  @override
  Widget build(BuildContext context) => MenuAnchor(
        menuChildren: [
          for (final m in ClaudeMode.values)
            MenuItemButton(
              leadingIcon: Icon(m == chat.mode ? Icons.check : null, size: 16),
              onPressed: () => chat.setMode(m),
              child: Text.rich(TextSpan(text: m.label, children: [
                TextSpan(
                    text: '   ${m.about}',
                    style: Theme.of(context).textTheme.bodySmall),
              ])),
            ),
        ],
        builder: (context, menu, _) => Tooltip(
          message: 'How much Claude asks in this chat',
          child: TextButton(
            key: const ValueKey('mode'),
            style: const ButtonStyle(
                visualDensity: VisualDensity.compact,
                padding: WidgetStatePropertyAll(
                    EdgeInsets.symmetric(horizontal: 8))),
            onPressed: () => menu.isOpen ? menu.close() : menu.open(),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text(chat.mode.label),
              const Icon(Icons.arrow_drop_down, size: 18),
            ]),
          ),
        ),
      );
}

/// One line for a command that keeps running beside the chat.
class _Running extends StatelessWidget {
  const _Running(this.command);
  final BackgroundCommand command;

  @override
  Widget build(BuildContext context) => Row(children: [
        const Icon(Icons.play_arrow, size: 16, color: Colors.green),
        const SizedBox(width: 6),
        Expanded(
            child: Tooltip(
          message: 'Running in ${command.folder}',
          child: Text(command.command,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: mono.copyWith(fontSize: 12)),
        )),
        TextButton(
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
            onPressed: command.stop,
            child: const Text('Stop')),
      ]);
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
