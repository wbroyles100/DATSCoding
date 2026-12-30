// The package has its own text field and search box. They are built on Flutter's
// old Material library, and lay out the whole file several times after each key.
// ignore_for_file: invalid_use_of_internal_member

import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_code_editor/flutter_code_editor.dart';
import 'package:material_ui/material_ui.dart';

import 'code_gutter.dart';
import 'code_text.dart';
import 'common.dart';

/// Shows a [CodeText] with colors, line numbers, folding, and search.
class CodeView extends StatefulWidget {
  const CodeView(
    this.text, {
    required this.focusNode,
    required this.scroll,
    super.key,
  });
  final CodeText text;
  final FocusNode focusNode;
  final ScrollController scroll;

  @override
  State<CodeView> createState() => _CodeViewState();
}

class _CodeViewState extends State<CodeView> {
  final _sideways = ScrollController();
  late final CodeText _text = widget.text;
  late final _search = _text.searchController;

  @override
  void initState() {
    super.initState();
    _search.codeFieldFocusNode = widget.focusNode;
  }

  @override
  void dispose() {
    _search.codeFieldFocusNode = null;
    _sideways.dispose();
    super.dispose();
  }

  String? _measured;
  double _width = 0;

  /// Room for the longest line, so that no line is broken in two.
  double get _textWidth {
    final text = _text.text;
    if (identical(text, _measured)) return _width;
    _measured = text;
    var most = 0;
    var longest = '';
    for (final line in text.split('\n')) {
      if (line.length * 4 <= most) continue;
      var n = 0;
      // Other characters can be twice as wide as the letters of this font.
      for (final c in line.codeUnits) {
        n += c == 9
            ? 4
            : c < 0x250
            ? 1
            : 2;
      }
      if (n > most) (most, longest) = (n, line);
    }
    final painter = TextPainter(
      text: TextSpan(text: longest, style: mono),
      textDirection: TextDirection.ltr,
    )..layout();
    _width = max(painter.width, most * mono.fontSize! * .56) + 40;
    painter.dispose();
    return _width;
  }

  /// Copies what is folded away too, which the text field does not know.
  void _copy(EditableTextState field, {required bool cut}) {
    Actions.invoke(
      field.context,
      cut
          ? const CopySelectionTextIntent.cut(SelectionChangedCause.toolbar)
          : CopySelectionTextIntent.copy,
    );
    field.hideToolbar();
  }

  Widget _menu(BuildContext context, EditableTextState field) =>
      AdaptiveTextSelectionToolbar.buttonItems(
        anchors: field.contextMenuAnchors,
        buttonItems: [
          for (final item in field.contextMenuButtonItems)
            switch (item.type) {
              ContextMenuButtonType.copy => item.copyWith(
                onPressed: () => _copy(field, cut: false),
              ),
              ContextMenuButtonType.cut => item.copyWith(
                onPressed: () => _copy(field, cut: true),
              ),
              _ => item,
            },
        ],
      );

  Widget _bar(ScrollController controller, Axis axis, Widget child) =>
      Scrollbar(
        controller: controller,
        notificationPredicate: (n) => n.metrics.axis == axis,
        child: child,
      );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final field = TextField(
      controller: _text,
      focusNode: widget.focusNode,
      scrollController: widget.scroll,
      expands: true,
      maxLines: null,
      textAlignVertical: TextAlignVertical.top,
      style: mono,
      autocorrect: false,
      enableSuggestions: false,
      contextMenuBuilder: _menu,
      // Even an empty decoration makes the text be laid out once more.
      decoration: null,
    );
    final page = LayoutBuilder(
      builder: (context, size) => SingleChildScrollView(
        controller: _sideways,
        scrollDirection: Axis.horizontal,
        child: ListenableBuilder(
          listenable: _text,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: CodeGutter.top),
            child: field,
          ),
          builder: (context, child) => SizedBox(
            width: max(size.maxWidth, _textWidth),
            height: size.maxHeight,
            child: child,
          ),
        ),
      ),
    );
    return ColoredBox(
      color: dark ? scheme.surface : scheme.surfaceContainerLowest,
      child: CodeTheme(
        data: codeColors(scheme.brightness),
        child: Actions(
          actions: _text.actions,
          child: CallbackShortcuts(
            bindings: {
              for (final key in [
                LogicalKeyboardKey.enter,
                LogicalKeyboardKey.numpadEnter,
              ])
                SingleActivator(key): _text.onEnterKeyAction,
              const SingleActivator(LogicalKeyboardKey.tab):
                  _text.onTabKeyAction,
              const SingleActivator(LogicalKeyboardKey.tab, shift: true):
                  _text.outdentSelection,
              const SingleActivator(LogicalKeyboardKey.slash, control: true):
                  _text.commentOutOrUncommentSelection,
              const SingleActivator(LogicalKeyboardKey.keyY, control: true):
                  _text.historyController.redo,
              const SingleActivator(LogicalKeyboardKey.keyF, control: true):
                  _text.showSearch,
              const SingleActivator(LogicalKeyboardKey.escape): _text.dismiss,
            },
            child: Row(
              children: [
                CodeGutter(
                  _text,
                  scroll: widget.scroll,
                  style: mono.copyWith(color: scheme.outline, height: 1),
                ),
                Expanded(
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: _bar(
                          widget.scroll,
                          Axis.vertical,
                          _bar(
                            _sideways,
                            Axis.horizontal,
                            ScrollConfiguration(
                              behavior: ScrollConfiguration.of(context)
                                  .copyWith(scrollbars: false),
                              child: page,
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        top: 6,
                        right: 18,
                        child: ListenableBuilder(
                          listenable: _search,
                          builder: (context, _) => _search.shouldShow
                              ? _SearchBox(_text)
                              : const SizedBox(),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SearchBox extends StatelessWidget {
  const _SearchBox(this.text);
  final CodeText text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final search = text.searchController;
    final found = search.navigationController;
    final how = search.settingsController;
    Widget button(IconData icon, String tip, VoidCallback go) => IconButton(
      onPressed: go,
      tooltip: tip,
      visualDensity: VisualDensity.compact,
      icon: Icon(icon, size: 18),
    );
    return Material(
      elevation: 3,
      color: scheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: ListenableBuilder(
          listenable: Listenable.merge([found, how]),
          builder: (context, _) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 150,
                child: TextField(
                  controller: how.patternController,
                  focusNode: search.patternFocusNode,
                  // With one line, Enter would also reach the code.
                  maxLines: null,
                  style: mono,
                  decoration: const InputDecoration(
                    hintText: 'Find',
                    isDense: true,
                    border: OutlineInputBorder(),
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 8,
                    ),
                  ),
                ),
              ),
              IconButton(
                onPressed: how.toggleCaseSensitivity,
                isSelected: how.value.isCaseSensitive,
                tooltip: 'Match upper and lower case',
                visualDensity: VisualDensity.compact,
                icon: Text(
                  'Aa',
                  style: TextStyle(
                    color: how.value.isCaseSensitive
                        ? scheme.primary
                        : scheme.outline,
                  ),
                ),
              ),
              Text(
                '${(found.value.currentMatchIndex ?? -1) + 1} / '
                '${found.value.totalMatchCount}',
              ),
              button(Icons.arrow_upward, 'Previous', found.movePrevious),
              button(Icons.arrow_downward, 'Next (Enter)', found.moveNext),
              button(Icons.close, 'Close (Esc)', text.dismiss),
            ],
          ),
        ),
      ),
    );
  }
}

CodeThemeData codeColors(Brightness b) => b == Brightness.dark ? _dark : _light;

final _light = _palette(
  text: const Color(0xFF1A1F27),
  keyword: const Color(0xFF1D4FB8),
  string: const Color(0xFF9C3A1E),
  comment: const Color(0xFF4A7350),
  number: const Color(0xFF0B6B5D),
  type: const Color(0xFF1B6A87),
  title: const Color(0xFF75500A),
  attribute: const Color(0xFF7B3F98),
  meta: const Color(0xFF5E5A86),
);

final _dark = _palette(
  text: const Color(0xFFDDE4E0),
  keyword: const Color(0xFF82B6EC),
  string: const Color(0xFFE0A58C),
  comment: const Color(0xFF82AB86),
  number: const Color(0xFFB9D8A6),
  type: const Color(0xFF62CDB8),
  title: const Color(0xFFE5D592),
  attribute: const Color(0xFFCBA6E3),
  meta: const Color(0xFFA9A6CF),
);

CodeThemeData _palette({
  required Color text,
  required Color keyword,
  required Color string,
  required Color comment,
  required Color number,
  required Color type,
  required Color title,
  required Color attribute,
  required Color meta,
}) => CodeThemeData(
  styles: {
    for (final (color, names) in [
      (text, ['root', 'subst', 'params', 'formula']),
      (
        keyword,
        ['keyword', 'literal', 'selector-tag', 'name', 'tag', 'meta-keyword'],
      ),
      (string, ['string', 'regexp', 'meta-string', 'addition', 'code']),
      (comment, ['comment', 'quote', 'doctag']),
      (number, ['number', 'symbol', 'bullet', 'link']),
      (type, ['type', 'built_in', 'builtin-name', 'selector-id']),
      (title, ['title', 'section', 'selector-class']),
      (
        attribute,
        [
          'attr',
          'attribute',
          'variable',
          'template-variable',
          'selector-attr',
          'selector-pseudo',
          'template-tag',
          'deletion',
        ],
      ),
      (meta, ['meta']),
    ])
      for (final n in names) n: TextStyle(color: color),
    'emphasis': const TextStyle(fontStyle: FontStyle.italic),
    'strong': const TextStyle(fontWeight: FontWeight.bold),
  },
);
