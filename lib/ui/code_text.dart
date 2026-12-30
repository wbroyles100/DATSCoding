// The package offers no setting for some of what is turned off here.
// ignore_for_file: implementation_imports, invalid_use_of_internal_member

import 'package:flutter/widgets.dart';
import 'package:flutter_code_editor/flutter_code_editor.dart';
import 'package:flutter_code_editor/src/autocomplete/autocompleter.dart';
import 'package:flutter_code_editor/src/code_field/search_result_highlighted_builder.dart';
import 'package:flutter_code_editor/src/history/code_history_controller.dart';
import 'package:flutter_code_editor/src/single_line_comments/parser/single_line_comments.dart';

import 'package:highlight/highlight_core.dart' show Node;

import 'code_language.dart';
import 'common.dart';

/// The text of a source file in the code editor.
///
/// It changes nothing by itself: tabs stay tabs, and a comment with the word
/// "readonly" is an ordinary comment. Because parts can be folded away, the
/// text of the file is [fullText], and never [text].
class CodeText extends CodeController {
  factory CodeText(String text, CodeLanguage language) {
    // From this list the package finds comments that hide or lock a line.
    SingleLineComments.byMode.clear();
    return CodeText._(text, language, language.indentOf(text));
  }

  CodeText._(String text, this.kind, this.indent)
    : super(text: text, language: kind.mode, modifiers: const []) {
    popupController.enabled = false;
    // The first step of the undo history.
    selection = const TextSelection.collapsed(offset: 0);
  }

  final CodeLanguage kind;

  /// What the Tab key puts in.
  final String indent;

  /// Called with the whole text if the package cannot handle an edit.
  void Function(String fullText)? onFailure;

  // Without this, all words are collected again after every key.
  @override
  // ignore: overridden_fields
  final Autocompleter autocompleter = _NoWords();

  @override
  // ignore: overridden_fields
  late final CodeHistoryController historyController = _History(this);

  @override
  Future<void> generateSuggestions() async {}

  @override
  set value(TextEditingValue now) {
    if (now.text.contains('\r\n')) {
      // Pasted from another program. The file gets its own line ends on saving.
      int moved(int at) => at < 0
          ? at
          : now.text.substring(0, at).replaceAll('\r\n', '\n').length;
      now = TextEditingValue(
        text: now.text.replaceAll('\r\n', '\n'),
        selection: now.selection.copyWith(
          baseOffset: moved(now.selection.baseOffset),
          extentOffset: moved(now.selection.extentOffset),
        ),
      );
    }
    try {
      if (_closesBlock(now)) {
        // As a replacement of the last step of the indentation.
        final at = selection.start;
        super.value = value.copyWith(
          selection: TextSelection(
            baseOffset: at - indent.length,
            extentOffset: at,
          ),
        );
        now = TextEditingValue(
          text: now.text.replaceRange(at - indent.length, at, ''),
          selection: TextSelection.collapsed(offset: at - indent.length + 1),
        );
      }
      super.value = now;
      // The package takes some changes for a backspace, by their length.
      if (code.hiddenRanges.ranges.isEmpty && fullText != now.text) {
        fullText = now.text;
        super.value = now;
      }
    } catch (e) {
      debugPrint('The code editor failed: $e');
      final failed = onFailure;
      if (failed == null) rethrow;
      failed(code.getEditResult(selection, now).fullTextAfter);
    }
  }

  /// Shows text that was read again from disk.
  void reload(String text) {
    final at = selection.isValid
        ? code.hiddenRanges.recoverPosition(
            selection.baseOffset,
            placeHiddenRanges: TextAffinity.downstream,
          )
        : 0;
    fullText = text;
    selection = code.hiddenRanges.cutSelection(
      TextSelection.collapsed(offset: at.clamp(0, text.length)),
    );
  }

  void _restore(String text, TextSelection at) {
    fullText = text;
    selection = code.hiddenRanges.cutSelection(at);
  }

  // ---- Keys ----

  /// Whether [now] is a closing brace typed as the first thing on a line that
  /// is one step too far to the right.
  bool _closesBlock(TextEditingValue now) {
    final at = selection.start;
    if (at < 0 ||
        !selection.isCollapsed ||
        now.text.length != text.length + 1 ||
        now.selection.baseOffset != at + 1 ||
        now.text[at] != '}') {
      return false;
    }
    final start = text.substring(0, at).lastIndexOf('\n') + 1;
    final line = text.substring(start, at);
    if (line.trim().isNotEmpty || !line.endsWith(indent)) return false;
    final above = text.substring(0, start).trimRight();
    final last = above.substring(above.lastIndexOf('\n') + 1);
    final depth = _leading(last).length;
    return last.endsWith('{') ? depth < line.length : depth <= line.length;
  }

  void _type(String s) {
    if (!selection.isValid) return;
    value = TextEditingValue(
      text: text.replaceRange(selection.start, selection.end, s),
      selection: TextSelection.collapsed(offset: selection.start + s.length),
    );
  }

  @override
  void onEnterKeyAction() {
    if (!selection.isValid) return;
    final before = text.substring(0, selection.start);
    final line = before.substring(before.lastIndexOf('\n') + 1);
    final code = line.trimRight();
    final deeper =
        code.endsWith('{') ||
        code.endsWith('(') ||
        code.endsWith('[') ||
        kind.comment == '#' && kind.mode != null && code.endsWith(':');
    _type('\n${_leading(line)}${deeper ? indent : ''}');
  }

  @override
  void onTabKeyAction() {
    if (!selection.isValid) return;
    if (selection.textInside(text).contains('\n')) return indentSelection();
    if (indent == '\t') return _type(indent);
    final column =
        selection.start -
        1 -
        (selection.start == 0
            ? -1
            : text.lastIndexOf('\n', selection.start - 1));
    _type(' ' * (indent.length - column % indent.length));
  }

  @override
  void indentSelection() =>
      modifySelectedLines((l) => l.trim().isEmpty ? l : '$indent$l');

  @override
  void outdentSelection() => modifySelectedLines((l) {
    if (l.startsWith('\t')) return l.substring(1);
    final width = indent == '\t' ? 4 : indent.length;
    var n = 0;
    while (n < width && n < l.length && l[n] == ' ') {
      n++;
    }
    return l.substring(n);
  });

  @override
  void commentOutOrUncommentSelection() {
    final mark = kind.comment;
    if (mark == null || !selection.isValid) return;
    final range = getSelectedLineRange();
    final lines = [
      for (final l in code.lines.lines.sublist(range.start, range.end))
        if (l.text.trim().isNotEmpty) l.text,
    ];
    if (lines.isEmpty) return;
    if (lines.every((l) => l.trimLeft().startsWith(mark))) {
      modifySelectedLines((l) {
        final at = l.indexOf(mark);
        if (l.trim().isEmpty) return l;
        final end = at + mark.length;
        return l.replaceRange(at, l.startsWith(' ', end) ? end + 1 : end, '');
      });
      return;
    }
    final column = lines
        .map((l) => _leading(l).length)
        .reduce((a, b) => a < b ? a : b);
    modifySelectedLines(
      (l) => l.trim().isEmpty ? l : l.replaceRange(column, column, '$mark '),
    );
  }

  static String _leading(String line) =>
      RegExp(r'^[ \t]*').firstMatch(line)![0]!;

  // ---- Colors ----

  List<Object?>? _spanOf;
  TextSpan? _span;

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    bool? withComposing,
  }) {
    final of = [
      code,
      style,
      CodeTheme.of(context),
      fullSearchResult,
      searchController.navigationController.value,
    ];
    final last = _spanOf;
    if (last != null &&
        identical(of[0], last[0]) &&
        [for (var i = 1; i < of.length; i++) of[i] == last[i]]
            .every((same) => same)) {
      return _span!;
    }
    _spanOf = of;
    var span = _colored(CodeTheme.of(context), style);
    // Colors must never change what is shown.
    if (span.toPlainText() != text) span = TextSpan(text: text, style: style);
    if (fullSearchResult.matches.isNotEmpty) {
      span = SearchResultHighlightedBuilder(
        searchResult: code.hiddenRanges.cutSearchResult(fullSearchResult),
        rootStyle: style,
        textSpan: span,
        searchNavigationState: searchController.navigationController.value,
      ).build();
    }
    return _span = span;
  }

  /// Flutter draws a tab as wide as a space. This makes it as wide as four, on
  /// the screen only.
  static final _wide = TextStyle(
    letterSpacing: 3 * mono.fontSize! * CodeText.letterWidth,
  );
  static final _tabs = RegExp('\t+');

  /// The width of a letter, for a font size of 1.
  static const letterWidth = .55;

  /// The package makes a span for every word and every line. Drawing takes much
  /// longer that way than with one for each stretch of the same color.
  TextSpan _colored(CodeThemeData? theme, TextStyle? base) {
    final spans = <TextSpan>[];
    final run = StringBuffer();
    TextStyle? runStyle;
    void end() {
      if (run.isEmpty) return;
      spans.add(TextSpan(text: run.toString(), style: runStyle));
      run.clear();
    }

    void add(List<Node> nodes, TextStyle? style) {
      for (final n in nodes) {
        final own = theme?.styles[n.className] ?? style;
        final value = n.value;
        if (value != null && value.isNotEmpty) {
          // Blanks look the same in every color.
          if (own != runStyle && value.trim().isNotEmpty) {
            end();
            runStyle = own;
          }
          var from = 0;
          for (final tabs in _tabs.allMatches(value)) {
            run.write(value.substring(from, tabs.start));
            end();
            spans.add(TextSpan(text: tabs[0], style: _wide));
            from = tabs.end;
          }
          run.write(value.substring(from));
        }
        if (n.children case final inner?) add(inner, own);
      }
    }

    add(code.visibleHighlighted?.nodes ?? const [], null);
    end();
    return TextSpan(style: base, children: spans);
  }
}

/// Keeps only the text of every step. The package keeps all it has worked out
/// about it as well, which takes hundreds of megabytes in a long file.
class _History extends CodeHistoryController {
  _History(CodeText text)
    : _steps = [_Step(text.fullText)],
      super(codeController: text);

  static const _pause = Duration(seconds: 2);

  final List<_Step> _steps;
  int _at = 0;
  DateTime _typed = DateTime(0);
  String _lastKey = '';

  @override
  void beforeCodeControllerValueChanged({
    required Code code,
    required TextSelection selection,
    required bool isTextChanging,
  }) {
    final full = selection.isValid
        ? code.hiddenRanges.recoverSelection(selection)
        : selection;
    final was = _steps[_at];
    if (code.text == was.text) {
      if (full != was.selection) _lastKey = '';
      was.selection = full;
      return;
    }
    _steps.removeRange(_at + 1, _steps.length);
    final now = DateTime.now();
    final key = _typedKey(was, code.text, full);
    // One step for a word that is typed without a pause.
    final goesOn =
        key.isNotEmpty &&
        _lastKey.isNotEmpty &&
        now.difference(_typed) < _pause &&
        !(key.trim().isEmpty && _lastKey.trim().isNotEmpty);
    _typed = now;
    _lastKey = key;
    if (goesOn) {
      was
        ..text = code.text
        ..selection = full;
      return;
    }
    was.leave = was.selection;
    _steps.add(_Step(code.text)..selection = full);
    if (_steps.length > CodeHistoryController.limit) _steps.removeAt(0);
    _at = _steps.length - 1;
  }

  /// The character that was typed, or nothing for any other change.
  static String _typedKey(_Step was, String text, TextSelection now) {
    final at = was.selection.baseOffset;
    if (!was.selection.isCollapsed ||
        at < 0 ||
        text.length != was.text.length + 1 ||
        now.baseOffset != at + 1 ||
        text[at] == '\n') {
      return '';
    }
    return text[at];
  }

  void _show(int at, TextSelection Function(_Step) selection) {
    if (at < 0 || at >= _steps.length) return;
    _at = at;
    _lastKey = '';
    final step = _steps[at];
    (codeController as CodeText)._restore(step.text, selection(step));
  }

  @override
  void undo() => _show(_at - 1, (s) => s.leave);
  @override
  void redo() => _show(_at + 1, (s) => s.selection);

  @override
  void deleteHistory() {
    _steps
      ..clear()
      ..add(_Step(codeController.fullText));
    _at = 0;
  }
}

class _Step {
  _Step(this.text);
  String text;

  /// The selection now, and when the step after this one was made. Both count
  /// in the whole text.
  TextSelection selection = const TextSelection.collapsed(offset: 0);
  TextSelection leave = const TextSelection.collapsed(offset: 0);
}

class _NoWords extends Autocompleter {
  @override
  set mode(_) {}
  @override
  set blacklist(List<String> value) {}
  @override
  void setText(Object key, String? text) {}
  @override
  Future<List<String>> getSuggestions(String prefix) async => const [];
}
