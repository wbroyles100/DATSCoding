import 'dart:ui' show AppExitResponse;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../core/chat.dart';
import '../core/chat_file.dart';
import '../core/lm_client.dart';
import '../core/workspace.dart';
import 'chat.dart';
import 'common.dart';
import 'databases_dialog.dart';
import 'editor.dart';
import 'file_tree.dart';
import 'memory_dialog.dart';
import 'save_chat_dialog.dart';
import 'settings_dialog.dart';
import 'split.dart';
import 'tab_strip.dart';
import 'theme.dart';

class Home extends StatefulWidget {
  const Home(this.state, {super.key});
  final AppState state;
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  AppState get state => widget.state;
  late final AppLifecycleListener _exit;

  /// The Windows part of the app says here which files were dropped on it.
  static const _drops = MethodChannel('dats_coding/drop');
  bool _asking = false;
  int _focusRequest = 0;

  // Set only while a divider is being dragged.
  double? _treeWidth;
  double? _editorShare;
  double _dragFrom = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final notice = state.notice;
      state.notice = null;
      if (!mounted || notice == null) return;
      showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
                  content: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 480),
                      child: SelectableText(notice)),
                  actions: [
                    FilledButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('OK')),
                  ]));
    });
    _drops.setMethodCallHandler((call) async {
      final chat = state.chat;
      if (call.method != 'files' || chat == null || !mounted) return;
      GlobalObjectKey<ChatPaneState>(chat)
          .currentState
          ?.addFiles((call.arguments as List).cast<String>());
    });
    _exit = AppLifecycleListener(onExitRequested: () async {
      // A second click on the window's close button must not ask twice.
      if (_asking) return AppExitResponse.cancel;
      _asking = true;
      try {
        if (!await _mayDiscardAll()) return AppExitResponse.cancel;
        final busy = state.chats.any((c) => c.busy);
        final running = _running(state.chats);
        if ((busy || running.isNotEmpty) &&
            (!mounted ||
                !await confirm(
                    context,
                    busy ? 'Stop the running chats?' : 'Stop what is running?',
                    [
                      if (busy) 'A chat is still working.',
                      if (running.isNotEmpty) running,
                    ]
                        .join('\n\n'),
                    'Stop and close'))) {
          return AppExitResponse.cancel;
        }
      } finally {
        _asking = false;
      }
      await state.stopChats();
      return AppExitResponse.exit;
    });
  }

  @override
  void dispose() {
    _drops.setMethodCallHandler(null);
    _exit.dispose();
    super.dispose();
  }

  /// Says which commands end when [chats] are closed. Empty if there are none.
  static String _running(List<ChatSession> chats) {
    final all = [for (final c in chats) ...c.running];
    if (all.isEmpty) return '';
    return '${all.length == 1 ? 'This is still running and will be stopped:' : 'These are still running and will be stopped:'}'
        '\n${all.map((c) => c.command).join('\n')}';
  }

  /// Asks before the unsaved edits in every tab are lost.
  Future<bool> _mayDiscardAll() async {
    final unsaved = state.unsaved;
    if (unsaved.isEmpty) return true;
    return confirm(
        context,
        'Discard your edits?',
        'These files have changes you have not saved:\n\n'
            '${unsaved.map((f) => f.path).join('\n')}',
        'Discard');
  }

  Future<void> _pickFolder() async {
    final dir = await getDirectoryPath(confirmButtonText: 'Open');
    if (dir != null) await _openFolder(dir);
  }

  Future<void> _openFolder(String dir) async {
    if (!mounted || !await _mayDiscardAll()) return;
    final running = _running(state.chats);
    if (running.isNotEmpty &&
        (!mounted ||
            !await confirm(
                context, 'Stop what is running?', running, 'Stop and open'))) {
      return;
    }
    final error = await state.openFolder(dir);
    if (mounted) showMessage(context, error);
  }

  Future<void> _addFolder() async {
    final dir = await getDirectoryPath(confirmButtonText: 'Add');
    if (dir != null && mounted) showMessage(context, state.addFolder(dir));
  }

  Future<void> _removeFolder(String name) async {
    final unsaved =
        state.unsaved.where((f) => f.path.startsWith('$name:/')).toList();
    if (unsaved.isNotEmpty &&
        !await confirm(
            context,
            'Discard your edits?',
            'These files have changes you have not saved:\n\n'
                '${unsaved.map((f) => f.path).join('\n')}',
            'Discard')) {
      return;
    }
    if (mounted) showMessage(context, state.removeFolder(name));
  }

  void _focusEditor() => setState(() => _focusRequest++);

  Future<void> _saveChat(ChatSession c) async {
    var saved = state.savedAs(c);
    if (saved != null && !saved.same) {
      if (!await confirm(
          context,
          'Overwrite the newer file?',
          '${saved.path} was changed after this chat was saved there. Saving '
              'replaces that version with this chat.',
          'Overwrite')) {
        return;
      }
    }
    if (!mounted) return;
    final path = saved?.path ?? await askChatName(context, state, c);
    // It may have gone on, or gone away, while the question was open.
    if (path == null || !mounted || !state.chats.contains(c) || c.busy) return;
    try {
      final said = await state.saveChat(c, path);
      if (mounted) showMessage(context, said);
    } on ToolError catch (e) {
      if (mounted) showMessage(context, e.message);
    }
  }

  Future<void> _openChat(String path) async {
    try {
      await state.openChat(path);
    } on ToolError catch (e) {
      if (mounted &&
          await confirm(context, 'This chat cannot be opened',
              '$path\n\n${e.message}', 'Open as text') &&
          mounted) {
        _openText(path);
      }
    }
  }

  void _openFile(String path) =>
      isChatPath(path) ? _openChat(path) : _openText(path);

  void _openText(String path) {
    final error = state.openFile(path);
    showMessage(context, error);
    if (error == null) _focusEditor();
  }

  void _selectFile(OpenFile f) {
    state.selectFile(f);
    _focusEditor();
  }

  void _cycleFile(int step) {
    state.cycleFile(step);
    _focusEditor();
  }

  Future<void> _closeFile(OpenFile f) async {
    if (f.dirty &&
        !await confirm(context, 'Discard your edits?',
            '${f.path} has changes you have not saved.', 'Discard')) {
      return;
    }
    if (!mounted) return;
    state.closeFile(f);
    _focusEditor();
  }

  Future<void> _save() async {
    final f = state.file;
    if (f == null || !f.dirty) return;
    if (state.diskChanged(f) &&
        !await confirm(
            context,
            'Overwrite the newer file?',
            '${f.path} was changed or deleted on disk after you opened it. '
                'Saving replaces that version with yours.',
            'Overwrite')) {
      return;
    }
    // The tab may have gone while the question was open.
    if (!mounted || !state.files.contains(f)) return;
    showMessage(context, state.saveFile(f));
  }

  Future<void> _closeChat(ChatSession c) async {
    final running = _running([c]);
    if (c.busy || c.items.isNotEmpty || running.isNotEmpty) {
      final go = await confirm(
          context,
          c.busy ? 'Stop and close this chat?' : 'Close this chat?',
          '"${c.title}" will be removed from the app. '
              'Your files stay as they are.'
              '${running.isEmpty ? '' : '\n\n$running'}',
          c.busy ? 'Stop and close' : 'Close chat');
      if (!go) return;
    }
    state.closeChat(c);
  }

  Future<void> _loadModel(LmModel m) async {
    final max = m.maxContextLength ?? 131072;
    final sizes = [8192, 16384, 32768, 65536, 131072, 262144]
        .where((s) => s <= max)
        .toList();
    if (sizes.isEmpty) sizes.add(max);
    var size = sizes.contains(state.settings.contextLength)
        ? state.settings.contextLength
        : sizes.last;
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Load ${m.name}'),
        content: SizedBox(
          width: 400,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('A longer context lets the model see more of your '
                'project, but needs more memory.'),
            const SizedBox(height: 14),
            DropdownButtonFormField<int>(
              initialValue: size,
              decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  labelText: 'Context length in tokens'),
              items: [
                for (final s in sizes)
                  DropdownMenuItem(value: s, child: Text('$s')),
              ],
              onChanged: (v) => size = v ?? size,
            ),
          ]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Load')),
        ],
      ),
    );
    if (go != true) return;
    await state.settings.set('context', size);
    final error = await state.loadModel(m, size);
    if (mounted) showMessage(context, error);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: state,
        builder: (context, _) => Scaffold(
          body: Column(children: [
            Shade.panel(child: _bar(context)),
            const Divider(height: 1),
            ?_banner(context),
            Expanded(
                child: state.workspace == null
                    ? _welcome(context)
                    : _shortcuts(_work(context))),
          ]),
        ),
      );

  /// Keys for the open files. The scope keeps them working after a click
  /// somewhere that takes the keyboard away from the text fields.
  Widget _shortcuts(Widget child) => CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyS, control: true): _save,
          const SingleActivator(LogicalKeyboardKey.keyW, control: true): () {
            final f = state.file;
            if (f != null) _closeFile(f);
          },
          const SingleActivator(LogicalKeyboardKey.tab, control: true): () =>
              _cycleFile(1),
          const SingleActivator(LogicalKeyboardKey.tab,
              control: true, shift: true): () => _cycleFile(-1),
        },
        child: FocusScope(autofocus: true, child: child),
      );

  void _memory() => showDialog<void>(
      context: context, builder: (_) => MemoryDialog(state));

  void _databases() => showDialog<void>(
      context: context, builder: (_) => DatabasesDialog(state.databases!));

  Widget _bar(BuildContext context) => ListenableBuilder(
      listenable: Listenable.merge(state.chats),
      builder: (context, _) => _barRow(context));

  Widget _barRow(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (dot, label) = switch (state.link) {
      Link.online => (Colors.green, 'Connected'),
      Link.checking => (scheme.outline, 'Connecting…'),
      Link.offline => (scheme.error, 'Not connected'),
    };
    final busy = state.chats.any((c) => c.busy && c.kind == 'local');
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: Row(children: [
        TextButton.icon(
            onPressed: _pickFolder,
            icon: const Icon(Icons.folder_open, size: 18),
            label: const Text('Open folder')),
        if (state.workspace != null)
          MenuAnchor(
            menuChildren: [
              MenuItemButton(
                  onPressed: () => state.newChat('local'),
                  child: const Text('Local model')),
              MenuItemButton(
                  onPressed: () => state.newChat('claude'),
                  child: const Text('Claude (runs Claude Code)')),
            ],
            builder: (context, menu, _) => TextButton.icon(
                onPressed: () => menu.isOpen ? menu.close() : menu.open(),
                icon: const Icon(Icons.add_comment_outlined, size: 18),
                label: const Text('New chat')),
          ),
        if (state.memory != null)
          Tooltip(
            message: 'What the models remember on this PC',
            child: MediaQuery.widthOf(context) < 800
                ? IconButton(
                    onPressed: _memory,
                    icon: const Icon(Icons.bookmark_border, size: 18))
                : TextButton.icon(
                    onPressed: _memory,
                    icon: const Icon(Icons.bookmark_border, size: 18),
                    label: const Text('Memory')),
          ),
        if (state.databases != null)
          Tooltip(
            message: 'Databases that chats may use',
            // In a small window the picture has to do.
            child: MediaQuery.widthOf(context) < 1000
                ? IconButton(
                    onPressed: _databases,
                    icon: const Icon(Icons.storage_outlined, size: 18))
                : TextButton.icon(
                    onPressed: _databases,
                    icon: const Icon(Icons.storage_outlined, size: 18),
                    label: const Text('Databases')),
          ),
        Expanded(
          child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
        Icon(Icons.circle, size: 10, color: dot),
        const SizedBox(width: 6),
        Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
        const SizedBox(width: 12),
        if (state.models.isNotEmpty)
          Flexible(flex: 3, child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 340),
            child: DropdownButton<String>(
              isExpanded: true,
              value: state.model?.id,
              underline: const SizedBox(),
              items: [
                for (final m in state.models)
                  DropdownMenuItem(
                      value: m.id,
                      child: Text('${m.name}${m.loaded ? ' (loaded)' : ''}',
                          overflow: TextOverflow.ellipsis)),
              ],
              onChanged:
                  busy ? null : (v) => state.settings.set('model', v),
            ),
          )),
          ]),
        ),
        IconButton(
            tooltip: 'Check the connection again',
            onPressed: state.refreshModels,
            icon: const Icon(Icons.refresh, size: 20)),
        IconButton(
            tooltip: 'Settings',
            onPressed: () => showDialog<void>(
                context: context, builder: (_) => SettingsDialog(state)),
            icon: const Icon(Icons.settings_outlined, size: 20)),
      ]),
    );
  }

  Widget? _banner(BuildContext context) {
    // These are about LM Studio, which Claude does not need.
    if (state.chat?.kind == 'claude') return null;
    final m = state.model;
    final (String, Widget?)? content;
    if (state.loadingModel) {
      content = ('Loading the model. A large one can take a few minutes.', null);
    } else if (state.link == Link.offline) {
      content = (
        state.linkError ?? 'Not connected.',
        TextButton(
            onPressed: state.refreshModels, child: const Text('Try again'))
      );
    } else if (state.link == Link.online && state.models.isEmpty) {
      content = ('LM Studio has no chat models yet. Download one there.', null);
    } else if (m != null && !m.loaded && m.maxContextLength != null) {
      content = (
        '${m.name} is not loaded.',
        TextButton(onPressed: () => _loadModel(m), child: const Text('Load'))
      );
    } else if (m != null && (m.contextLength ?? 16384) < 16384) {
      content = (
        '${m.name} is loaded with a context of only ${m.contextLength} tokens. '
            'Coding works better with 16384 or more. Unload it in LM Studio, '
            'then load it again here.',
        null
      );
    } else {
      content = null;
    }
    if (content == null) return null;
    final (text, action) = content;
    return Container(
      width: double.infinity,
      color: Theme.of(context).colorScheme.tertiaryContainer,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Row(children: [Expanded(child: Text(text)), ?action]),
    );
  }

  Widget _welcome(BuildContext context) => Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('Open a folder to start',
                style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 16),
            FilledButton.icon(
                onPressed: _pickFolder,
                icon: const Icon(Icons.folder_open),
                label: const Text('Open folder')),
            const SizedBox(height: 20),
            for (final f in state.settings.recent)
              ListTile(
                  dense: true,
                  leading: const Icon(Icons.history, size: 18),
                  title: Text(f, overflow: TextOverflow.ellipsis),
                  onTap: () => _openFolder(f)),
          ]),
        ),
      );

  Widget _chats() => Column(children: [
        SizedBox(
          height: 36,
          child: Shade.panel(child: ListenableBuilder(
            listenable: Listenable.merge(state.chats),
            builder: (context, _) => Row(children: [
              Expanded(child: TabStrip<ChatSession>(
              tabs: state.chats,
              active: state.chat,
              info: (_, c) => TabInfo(c.title,
                  name: c.title,
                  tooltip: '${c.title}'
                      '${c.kind == 'claude' ? ' (Claude)' : ' (local model)'}'
                      '${c.waiting ? ' – needs your answer' : c.busy ? ' – working' : state.finished(c) ? ' – finished' : ''}',
                  mark: c.waiting
                      ? Icons.front_hand_outlined
                      : c.busy
                          ? Icons.more_horiz
                          : state.finished(c)
                              ? Icons.check_circle_outline
                              : null),
              onSelect: state.selectChat,
              onClose: _closeChat,
              )),
              if (state.chat case final c?)
                IconButton(
                    tooltip: 'Save chat',
                    onPressed: c.busy || c.items.isEmpty
                        ? null
                        : () => _saveChat(c),
                    icon: const Icon(Icons.save_outlined, size: 18)),
            ]),
          )),
        ),
        const Divider(height: 1),
        Expanded(
          // Kept alive, like the open files, so that drafts are not lost.
          child: Stack(fit: StackFit.expand, children: [
            for (final c in state.chats)
              Offstage(
                key: ObjectKey(c),
                offstage: c != state.chat,
                child: TickerMode(
                  enabled: c == state.chat,
                  child: ExcludeFocus(
                    excluding: c != state.chat,
                    child: ChatPane(state, c,
                        key: GlobalObjectKey<ChatPaneState>(c),
                        active: c == state.chat),
                  ),
                ),
              ),
          ]),
        ),
      ]);

  Widget _work(BuildContext context) {
    final settings = state.settings;
    return LayoutBuilder(builder: (context, size) {
      final total = size.maxWidth;
      final panes = PaneWidths(total,
          tree: total > 700 ? _treeWidth ?? settings.treeWidth : null,
          editorShare:
              state.file == null ? null : _editorShare ?? settings.editorShare);
      return Row(children: [
        if (total > 700) ...[
          SizedBox(
              width: panes.tree,
              child:
                  Shade.panel(child: FileTree(state,
                      onOpen: _openFile,
                      onOpenText: _openText,
                      onAddFolder: _addFolder,
                      onRemoveFolder: _removeFolder))),
          SplitHandle(
            key: const ValueKey('tree handle'),
            onStart: () => _dragFrom = panes.tree,
            onDrag: (dx) => setState(() => _treeWidth =
                PaneWidths(total,
                        tree: _dragFrom + dx,
                        editorShare:
                            state.file == null ? null : settings.editorShare)
                    .tree),
            onEnd: () async {
              // Saved once, at the end, not on every movement.
              final w = _treeWidth;
              if (w != null) await settings.set('treeWidth', w);
              _treeWidth = null;
            },
            onReset: () => settings.set('treeWidth', null),
          ),
        ],
        Expanded(
            key: const ValueKey('chat'),
            child: _chats()),
        if (state.file != null) ...[
          SplitHandle(
            key: const ValueKey('editor handle'),
            onStart: () => _dragFrom = panes.editor,
            onDrag: (dx) => setState(() => _editorShare = PaneWidths(total,
                        tree: total > 700 ? settings.treeWidth : null,
                        editorShare: (_dragFrom - dx) / total)
                    .editor /
                total),
            onEnd: () async {
              final s = _editorShare;
              if (s != null) await settings.set('editorShare', s);
              _editorShare = null;
            },
            onReset: () => settings.set('editorShare', null),
          ),
          SizedBox(
              width: panes.editor,
              child: Editor(state,
                  onSelect: _selectFile,
                  onClose: _closeFile,
                  onSave: _save,
                  focusRequest: _focusRequest)),
        ],
      ]);
    });
  }
}
