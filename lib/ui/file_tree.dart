import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../app_state.dart';
import '../core/workspace.dart';

class FileTree extends StatefulWidget {
  const FileTree(this.state,
      {required this.onOpen,
      required this.onAddFolder,
      required this.onRemoveFolder,
      super.key});
  final AppState state;
  final void Function(String path) onOpen;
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
  int _revision = -1;
  String? _root;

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
    return Column(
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
                  itemExtent: 26,
                  itemBuilder: (context, i) {
                    final (e, depth) = _rows[i];
                    if (depth < 0) return _added(context, ws, e.path);
                    final isDir = e is Directory;
                    final name = p.basename(e.path);
                    final path = ws.relative(e.path);
                    final selected = state.file?.path == path;
                    return Material(
                      color: selected
                          ? scheme.secondaryContainer
                          : Colors.transparent,
                      child: InkWell(
                        onTap: () {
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
                    );
                  },
                ),
        ),
      ],
    );
  }
}
