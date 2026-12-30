import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../core/memory.dart';
import '../core/workspace.dart';
import 'common.dart';

/// Shows the memory file, to read or edit.
class MemoryDialog extends StatefulWidget {
  const MemoryDialog(this.state, {super.key});
  final AppState state;
  @override
  State<MemoryDialog> createState() => _MemoryDialogState();
}

class _MemoryDialogState extends State<MemoryDialog> {
  late final Memory _memory = widget.state.memory!;
  final _text = TextEditingController();
  TextFile? _opened;
  String? _error;

  /// Not shown when the file is damaged, so that it cannot be replaced.
  bool _readable = true;

  @override
  void initState() {
    super.initState();
    try {
      _opened = _memory.load();
      _text.text = _opened?.text ?? Memory.heading;
    } on ToolError catch (e) {
      _readable = false;
      _error = '${e.message} Open it in Notepad to look at it.';
    }
    _text.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    try {
      final now = _memory.load();
      if (now?.text != _opened?.text &&
          !await confirm(
              context,
              'Replace the newer text?',
              'The memory was changed after you opened it here. Saving '
                  'replaces that version with yours.',
              'Replace')) {
        return;
      }
      if (_text.text != now?.text) _memory.write(_text.text, like: now);
      if (mounted) Navigator.pop(context);
    } on ToolError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _notepad() async {
    final edited = _readable && _text.text != (_opened?.text ?? Memory.heading);
    try {
      if (!_memory.file.existsSync()) _memory.write(Memory.heading);
      await Process.start('notepad.exe', [_memory.file.path],
          mode: ProcessStartMode.detached);
      // What is shown here would soon be old, unless it was edited.
      if (mounted && !edited) Navigator.pop(context);
    } on ToolError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on ProcessException catch (e) {
      if (mounted) setState(() => _error = 'Notepad did not start: ${e.message}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final small = Theme.of(context).textTheme.bodySmall;
    final length = widget.state.model?.contextLength ??
        widget.state.settings.contextLength;
    final limit = Memory.limitFor(length);
    final long = _text.text.trim().length > limit;
    return AlertDialog(
      title: const Text('Memory'),
      content: SizedBox(
        width: 620,
        child: SingleChildScrollView(
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 10,
              children: [
                if (_readable)
                  TextField(
                      controller: _text,
                      minLines: 10,
                      maxLines: 16,
                      autofocus: true,
                      style: mono,
                      decoration:
                          const InputDecoration(border: OutlineInputBorder())),
                if (_error != null)
                  Text(_error!, style: TextStyle(color: scheme.error)),
                if (long)
                  Text(
                      'This is longer than the local model can be given: it '
                      'sees only the first $limit characters.',
                      style: TextStyle(color: scheme.error)),
                Text(
                    'Every chat on this PC sees this, and Claude chats send it '
                    'to Claude. Do not store passwords.',
                    style: small),
                SelectableText(_memory.file.path, style: small),
              ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _notepad, child: const Text('Open in Notepad')),
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel')),
        if (_readable)
          FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
