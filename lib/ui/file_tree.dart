import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../app_state.dart';
import '../core/chat_file.dart';
import '../core/workspace.dart';
import 'common.dart';
import 'new_folder_dialog.dart';

class FileTree extends StatefulWidget {
  const FileTree(this.state,
      {required this.onOpen,
      required this.onOpenText,
      required this.onAddFolder,
      required this.onRemoveFolder,
      super.key});
  final AppState state;
  final void Function(String path) onOpen;

  /// Opens a saved chat in the editor.
  final void Function(String path) onOpenText;
  final VoidCallback onAddFolder;
  final void Function(String name) onRemoveFolder;

  @override
  State<FileTree> createState() => _FileTreeState();
}

class _FileTreeState extends State<FileTree> {
  final Set<String> _open = {};
  List<(FileSystemEntity, int)> _rows = [];

  /// Added folders that are folded up. A new one shows its files.
  final Set<String> _folded = {};

  /// The folder that was just made here. It is marked until the next click.
  String? _made;
  final _scroll = ScrollController();
  static const _lineHeight = 26.0;
  int _revision = -1;
  String? _root;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _read() {
    final ws = widget.state.workspace!;
    if (_root != ws.root) _open.clear();
    _root = ws.root;
    _revision = widget.state.revision;
    _rows = [];
    void walk(String dir, int depth) {
      for (final e in ws.children(dir)) {
        if (p.basename(e.path) == '.git') continue;
        _rows.add((e, depth));
        if (e is Directory && _open.contains(e.path)) walk(e.path, depth + 1);
      }
    }

    walk(ws.root, 0);
    for (final root in ws.added.values) {
      _rows.add((Directory(root), -1));
      if (!_folded.contains(root)) walk(root, 0);
    }
  }

  /// Gives [child] the right-click menu for the file or folder [full]. The menu
  /// key and Shift+F10 open it too. New folders are made in [folder].
  Widget _menu(String full, Widget child, {String? folder}) => Builder(builder: (context) {
        void open([Offset? at]) => _showMenu(context, full, folder ?? full, at);
        return CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.contextMenu): open,
            const SingleActivator(LogicalKeyboardKey.f10, shift: true): open,
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onSecondaryTapUp: (d) => open(d.globalPosition),
            child: child,
          ),
        );
      });

  Future<void> _showMenu(
      BuildContext line, String full, String folder, Offset? at) async {
    final text = isChatPath(full) && FileSystemEntity.isFileSync(full);
    final screen =
        Navigator.of(line).overlay!.context.findRenderObject()! as RenderBox;
    final box = line.findRenderObject()! as RenderBox;
    final spot =
        screen.globalToLocal(at ?? box.localToGlobal(const Offset(24, 24)));
    final go = await showMenu<String>(
      context: line,
      position:
          RelativeRect.fromRect(spot & Size.zero, Offset.zero & screen.size),
      items: [
        const PopupMenuItem(value: 'new', height: 36, child: Text('New subfolder…')),
        const PopupMenuItem(
            value: 'explorer', height: 36, child: Text('Open in File Explorer')),
        if (text)
          const PopupMenuItem(value: 'text', height: 36, child: Text('Open as text')),
      ],
    );
    if (go == 'new' && mounted) return _newFolder(folder);
    if (go == 'text' && mounted) {
      return widget.onOpenText(widget.state.workspace!.relative(full));
    }
    if (go != 'explorer') return;
    final problem = await widget.state.showInExplorer(full);
    if (mounted) showMessage(context, problem);
  }

  Future<void> _newFolder(String parent) async {
    final made =
        await newFolder(context, widget.state.workspace!, parent);
    if (made == null || !mounted) return;
    _folded.remove(parent);
    _open.add(parent);
    _made = made;
    widget.state.filesChanged();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final i = _rows.indexWhere((r) => r.$1.path == made);
      if (i < 0 || !_scroll.hasClients) return;
      final at = _scroll.position;
      final top = i * _lineHeight;
      if (top < at.pixels || top + _lineHeight > at.pixels + at.viewportDimension) {
        _scroll.jumpTo((top - at.viewportDimension / 2)
            .clamp(0.0, at.maxScrollExtent));
      }
    });
  }

  /// The line of a folder that was added to the project.
  Widget _added(BuildContext context, Workspace ws, String root) {
    final name =
        ws.added.entries.firstWhere((a) => a.value == root).key;
    return Tooltip(
      message: root,
      waitDuration: const Duration(milliseconds: 500),
      child: InkWell(
        onTap: () => setState(() {
          if (!_folded.remove(root)) _folded.add(root);
          _read();
        }),
        child: Padding(
          padding: const EdgeInsets.only(left: 8, right: 4),
          child: Row(children: [
            Icon(
                _folded.contains(root) ? Icons.chevron_right : Icons.expand_more,
                size: 16),
            const SizedBox(width: 6),
            Expanded(
                child: Text(name,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall)),
            IconButton(
                tooltip: 'Remove from project (stays on disk)',
                iconSize: 14,
                padding: EdgeInsets.zero,
                constraints:
                    const BoxConstraints.tightFor(width: 24, height: 24),
                onPressed: () => widget.onRemoveFolder(name),
                icon: const Icon(Icons.close)),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final ws = state.workspace!;
    if (_root != ws.root || _revision != state.revision) _read();
    final scheme = Theme.of(context).colorScheme;
    // Beside the lines, and on the name above them, it is the open folder.
    return _menu(ws.root, Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 4, 2),
          child: Row(children: [
            Expanded(
                child: Text(ws.name,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall)),
            MenuAnchor(
              menuChildren: [
                MenuItemButton(
                    onPressed: state.filesChanged,
                    child: const Text('Refresh files')),
                MenuItemButton(
                    onPressed: widget.onAddFolder,
                    child: const Text('Add folder to project…')),
              ],
              builder: (context, menu, _) => IconButton(
                  tooltip: 'Project',
                  iconSize: 18,
                  onPressed: () => menu.isOpen ? menu.close() : menu.open(),
                  icon: const Icon(Icons.more_vert)),
            ),
          ]),
        ),
        Expanded(
          child: _rows.isEmpty
              ? const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text('This folder is empty. Ask the model to start '
                      'something in it.'))
              : ListView.builder(
                  itemCount: _rows.length,
                  controller: _scroll,
                  itemExtent: _lineHeight,
                  itemBuilder: (context, i) {
                    final (e, depth) = _rows[i];
                    if (depth < 0) {
                      return _menu(e.path, _added(context, ws, e.path));
                    }
                    final isDir = e is Directory;
                    final name = p.basename(e.path);
                    final path = ws.relative(e.path);
                    final selected = _made == null
                        ? state.file?.path == path
                        : _made == e.path;
                    return _menu(e.path, Material(
                      color: selected
                          ? scheme.secondaryContainer
                          : Colors.transparent,
                      child: InkWell(
                        onTap: () {
                          setState(() => _made = null);
                          if (!isDir) return widget.onOpen(path);
                          setState(() {
                            if (!_open.remove(e.path)) _open.add(e.path);
                            _read();
                          });
                        },
                        child: Padding(
                          padding: EdgeInsets.only(left: 8.0 + depth * 14),
                          child: Row(children: [
                            Icon(
                                isDir
                                    ? (_open.contains(e.path)
                                        ? Icons.expand_more
                                        : Icons.chevron_right)
                                    : Icons.description_outlined,
                                size: 16,
                                color: scheme.onSurfaceVariant),
                            const SizedBox(width: 6),
                            Expanded(
                                child: Text(name,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                        fontSize: 13,
                                        color: isDir && Workspace.isSkipped(name)
                                            ? scheme.outline
                                            : null))),
                          ]),
                        ),
                      ),
                    ), folder: isDir ? null : p.dirname(e.path));
                  },
                ),
        ),
      ],
    ));
  }
}
