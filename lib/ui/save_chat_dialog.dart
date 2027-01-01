import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../core/chat.dart';
import '../core/chat_file.dart';
import '../core/workspace.dart';
import 'common.dart';

/// Asks for the name of the file for [chat], and before another file is
/// replaced. Gives back the path in the project, or null.
Future<String?> askChatName(
        BuildContext context, AppState state, ChatSession chat) =>
    showDialog<String>(
        context: context, builder: (_) => _SaveChat(state, chat));

class _SaveChat extends StatefulWidget {
  const _SaveChat(this.state, this.chat);
  final AppState state;
  final ChatSession chat;

  @override
  State<_SaveChat> createState() => _SaveChatState();
}

class _SaveChatState extends State<_SaveChat> {
  late final _name =
      TextEditingController(text: widget.state.chatNameFor(widget.chat));
  final _focus = FocusNode();
  String? _problem;

  @override
  void initState() {
    super.initState();
    // Typing replaces the name, not the extension.
    _name.selection = TextSelection(
        baseOffset: 0, extentOffset: _name.text.length - chatExtension.length);
  }

  @override
  void dispose() {
    _name.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    var name = _name.text.trim();
    if (name.isNotEmpty && !isChatPath(name)) name += chatExtension;
    final base = isChatPath(name)
        ? name.substring(0, name.length - chatExtension.length)
        : name;
    final problem = Workspace.nameProblem(base) ?? Workspace.nameProblem(name);
    if (problem != null) {
      setState(() => _problem = problem);
      return _focus.requestFocus();
    }
    if (widget.state.exists(name) &&
        !await confirm(context, 'Replace the file?',
            'There is already a file "$name" in the project folder.', 'Replace')) {
      return;
    }
    if (mounted) Navigator.pop(context, name);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Save chat'),
        scrollable: true,
        content: SizedBox(
          width: 400,
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: _name,
                  focusNode: _focus,
                  autofocus: true,
                  decoration: InputDecoration(
                      labelText: 'Name, in ${widget.state.workspace!.name}',
                      errorText: _problem,
                      errorMaxLines: 4),
                  onChanged: (_) {
                    if (_problem != null) setState(() => _problem = null);
                  },
                  onSubmitted: (_) => _save(),
                ),
                const SizedBox(height: 14),
                const Text('The file holds everything in the chat, also file '
                    'contents and query results.'),
              ]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(onPressed: _save, child: const Text('Save')),
        ],
      );
}
