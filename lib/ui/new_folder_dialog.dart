import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../core/workspace.dart';

/// Asks for a name and makes a folder with it in [parent]. Gives back where it
/// is, or null when it was cancelled.
Future<String?> newFolder(
        BuildContext context, Workspace workspace, String parent) =>
    showDialog<String>(
        context: context, builder: (_) => _NewFolder(workspace, parent));

class _NewFolder extends StatefulWidget {
  const _NewFolder(this.workspace, this.parent);
  final Workspace workspace;
  final String parent;

  @override
  State<_NewFolder> createState() => _NewFolderState();
}

class _NewFolderState extends State<_NewFolder> {
  final _name = TextEditingController();
  final _focus = FocusNode();
  String? _problem;

  @override
  void dispose() {
    _name.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _create() {
    try {
      Navigator.pop(
          context, widget.workspace.newFolder(widget.parent, _name.text));
    } on ToolError catch (e) {
      setState(() => _problem = e.message);
      _focus.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('New subfolder'),
        content: SizedBox(
          width: 360,
          child: TextField(
            controller: _name,
            focusNode: _focus,
            autofocus: true,
            decoration: InputDecoration(
                labelText: 'Name, in ${p.basename(widget.parent)}',
                errorText: _problem,
                errorMaxLines: 4),
            onChanged: (_) {
              if (_problem != null) setState(() => _problem = null);
            },
            onSubmitted: (_) => _create(),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(onPressed: _create, child: const Text('Create')),
        ],
      );
}
