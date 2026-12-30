import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import 'code_language.dart';
import 'code_text.dart';
import 'code_view.dart';
import 'common.dart';
import 'image_view.dart';
import 'tab_strip.dart';
import 'theme.dart';

/// The open files: a row of tabs, and the text of the active one.
class Editor extends StatelessWidget {
  const Editor(this.state,
      {required this.onSelect,
      required this.onClose,
      required this.onSave,
      required this.focusRequest,
      super.key});

  final AppState state;
  final void Function(OpenFile file) onSelect;
  final void Function(OpenFile file) onClose;
  final VoidCallback onSave;

  /// When this changes, the active file takes the keyboard.
  final int focusRequest;

  @override
  Widget build(BuildContext context) {
    final active = state.file!;
    final labels = tabLabels([for (final f in state.files) f.path]);
    return Column(children: [
      SizedBox(
        height: 36,
        child: Shade.panel(child: Row(children: [
          Expanded(
              child: TabStrip<OpenFile>(
            tabs: state.files,
            active: active,
            info: (i, f) => TabInfo(labels[i],
                name: f.path,
                tooltip: f.dirty ? '${f.path} (unsaved)' : null,
                mark: f.dirty ? Icons.circle : null),
            onSelect: onSelect,
            onClose: onClose,
          )),
          if (active.image == null) TextButton(
              onPressed: active.dirty ? onSave : null,
              child: const Text('Save')),
        ])),
      ),
      const Divider(height: 1),
      Expanded(
        // Every file keeps its own text field, so that undo, the cursor, and
        // the scroll position are still there when its tab comes back.
        // (IndexedStack would mix them up when an earlier tab is closed.)
        child: Stack(fit: StackFit.expand, children: [
          for (final f in state.files)
            Offstage(
              key: ObjectKey(f),
              offstage: f != active,
              child: TickerMode(
                enabled: f == active,
                child: ExcludeFocus(
                  excluding: f != active,
                  child: f.image != null
                      ? ImageView(f.image!)
                      : _FileView(state, f,
                          active: f == active, focusRequest: focusRequest),
                ),
              ),
            ),
        ]),
      ),
    ]);
  }
}

class _FileView extends StatefulWidget {
  const _FileView(this.state, this.file,
      {required this.active, required this.focusRequest});
  final AppState state;
  final OpenFile file;
  final bool active;
  final int focusRequest;

  @override
  State<_FileView> createState() => _FileViewState();
}

class _FileViewState extends State<_FileView> {
  /// Above these sizes the code editor needs more than about a tenth of a
  /// second for a key.
  static const _maxLines = 1000, _maxChars = 40000, _maxLine = 2000;

  late final _language = CodeLanguage.of(widget.file.path);
  late TextEditingController _text;
  final _scroll = ScrollController();
  final _focus = FocusNode();
  late int _reloads;

  @override
  void initState() {
    super.initState();
    _reloads = widget.file.reloads;
    _text = _open(widget.file.text);
    widget.state.addListener(_reload);
    if (widget.active) _takeFocus();
  }

  @override
  void didUpdateWidget(_FileView old) {
    super.didUpdateWidget(old);
    if (widget.active && widget.focusRequest != old.focusRequest) _takeFocus();
  }

  @override
  void dispose() {
    widget.state.removeListener(_reload);
    _text.dispose();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// [slack] lets a file grow a little before the editor changes.
  static bool _isLong(String text, [double slack = 1]) =>
      text.length > _maxChars * slack ||
      '\n'.allMatches(text).length >= _maxLines * slack ||
      text.split('\n').any((l) => l.length > _maxLine * slack);

  TextEditingController _open(String text) {
    if (!_isLong(text)) {
      try {
        return CodeText(text, _language)
          ..onFailure = _toPlain
          ..addListener(_edited);
      } catch (e) {
        debugPrint('The code editor cannot show ${widget.file.path}: $e');
      }
    }
    return _plain(text, 0);
  }

  TextEditingController _plain(String text, int at) =>
      TextEditingController.fromValue(TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: min(at, text.length))))
        ..addListener(_edited);

  String get _fullText => switch (_text) {
        final CodeText c => c.fullText,
        final t => t.text,
      };

  /// Goes on in the plain editor, with the same text.
  void _toPlain(String text) {
    final old = _text;
    if (old is! CodeText) return;
    final at = max(0, old.selection.extentOffset);
    old
      ..onFailure = null
      ..removeListener(_edited);
    setState(() => _text = _plain(text, at));
    _edited();
    // Its text field is still on the screen until the next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    if (widget.active && _focus.hasFocus) _takeFocus();
  }

  void _takeFocus() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !widget.active) return;
        final at = _scroll.hasClients ? _scroll.offset : 0.0;
        _focus.requestFocus();
        _keepScroll(at, 2);
      });

  /// A text field scrolls to its cursor when it gets the keyboard, but a tab
  /// should come back as it was left. The scrolling starts within two frames.
  void _keepScroll(double at, int frames) {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        _scroll.jumpTo(at.clamp(0, _scroll.position.maxScrollExtent));
        if (frames > 1) _keepScroll(at, frames - 1);
      })
      ..scheduleFrame();
  }

  void _edited() {
    final text = _fullText;
    if (text == widget.file.text) return;
    widget.state.editFile(widget.file, text);
    if (_text is CodeText && _isLong(text, 1.25)) {
      // Not while the editor still works on this change.
      WidgetsBinding.instance
        ..addPostFrameCallback((_) {
          if (mounted) _toPlain(_fullText);
        })
        ..scheduleFrame();
    }
  }

  /// Shows text that was read again from disk.
  void _reload() {
    final f = widget.file;
    if (_reloads == f.reloads) return;
    _reloads = f.reloads;
    if (_text case final CodeText c) {
      if (_isLong(f.text, 1.25)) return _toPlain(f.text);
      try {
        return c.reload(f.text);
      } catch (e) {
        debugPrint('The code editor cannot show ${f.path}: $e');
        return _toPlain(f.text);
      }
    }
    final at = max(0, min(_text.selection.baseOffset, f.text.length));
    _text.value = TextEditingValue(
        text: f.text, selection: TextSelection.collapsed(offset: at));
  }

  /// The Tab key in the plain editor.
  void _tab() {
    final v = _text.value;
    if (!v.selection.isValid) return;
    final s = _language.indentOf(v.text);
    _text.value = TextEditingValue(
        text: v.text.replaceRange(v.selection.start, v.selection.end, s),
        selection:
            TextSelection.collapsed(offset: v.selection.start + s.length));
  }

  @override
  Widget build(BuildContext context) {
    if (_text case final CodeText c) {
      return CodeView(c, focusNode: _focus, scroll: _scroll);
    }
    return Column(children: [
      Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        color: Theme.of(context).colorScheme.surfaceContainer,
        child: Text('Long file: shown without colors, so that typing stays fast.',
            style: Theme.of(context).textTheme.bodySmall),
      ),
      Expanded(
        child: CallbackShortcuts(
          bindings: {const SingleActivator(LogicalKeyboardKey.tab): _tab},
          child: TextField(
            controller: _text,
            scrollController: _scroll,
            focusNode: _focus,
            expands: true,
            maxLines: null,
            textAlignVertical: TextAlignVertical.top,
            style: mono,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(
                border: InputBorder.none, contentPadding: EdgeInsets.all(12)),
          ),
        ),
      ),
    ]);
  }
}

/// File names for tabs, with as many parent folders as it takes to tell files
/// with the same name apart.
List<String> tabLabels(List<String> paths) {
  final parts = [for (final p in paths) p.split('/')];
  String tail(List<String> s, int n) =>
      s.sublist(max(0, s.length - n)).join('/');
  return [
    for (final (i, mine) in parts.indexed)
      () {
        var n = 1;
        while (n < mine.length &&
            parts.indexed.any((o) => o.$1 != i && tail(o.$2, n) == tail(mine, n))) {
          n++;
        }
        return tail(mine, n);
      }(),
  ];
}
