import 'dart:math';

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:material_ui/material_ui.dart';

/// Widths of the file tree, chat, and editor for a window [total] wide.
/// A pane that is not shown has width 0. The chat takes what is left.
class PaneWidths {
  PaneWidths._(this.tree, this.chat, this.editor);

  /// [tree] is null when the tree is hidden, and [editorShare] (of the whole
  /// width) is null when no file is open.
  factory PaneWidths(double total, {double? tree, double? editorShare}) {
    final handles = [tree, editorShare].nonNulls.length * SplitHandle.width;
    final room = max(0.0, total - handles);
    final others = minChat + (editorShare == null ? 0 : minEditor);
    final t =
        tree == null ? 0.0 : min(room, tree.clamp(minTree, max(minTree, room - others)));
    final rest = room - t;
    final double e;
    if (editorShare == null) {
      e = 0;
    } else if (rest < minChat + minEditor) {
      // Too narrow for both: share what there is.
      e = rest * minEditor / (minChat + minEditor);
    } else {
      e = (total * editorShare).clamp(minEditor, rest - minChat);
    }
    return PaneWidths._(t.toDouble(), rest - e, e);
  }

  static const minTree = 140.0;
  static const minChat = 320.0;
  static const minEditor = 260.0;

  final double tree;
  final double chat;
  final double editor;
}

/// The line between two panes. Drag it to resize, double-click it to reset.
class SplitHandle extends StatefulWidget {
  const SplitHandle(
      {required this.onStart,
      required this.onDrag,
      required this.onEnd,
      required this.onReset,
      super.key});

  static const width = 8.0;

  final VoidCallback onStart;

  /// Gets the distance from where the drag began.
  final void Function(double dx) onDrag;
  final VoidCallback onEnd;
  final VoidCallback onReset;

  @override
  State<SplitHandle> createState() => _SplitHandleState();
}

class _SplitHandleState extends State<SplitHandle> {
  bool _hover = false;
  bool _dragging = false;
  double _from = 0;

  void _end() {
    setState(() => _dragging = false);
    widget.onEnd();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final lit = _hover || _dragging;
    return MouseRegion(
      cursor: SystemMouseCursors.resizeLeftRight,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onHorizontalDragStart: (d) {
          _from = d.globalPosition.dx;
          setState(() => _dragging = true);
          widget.onStart();
        },
        onHorizontalDragUpdate: (d) =>
            widget.onDrag(d.globalPosition.dx - _from),
        onHorizontalDragEnd: (_) => _end(),
        onHorizontalDragCancel: () {
          if (_dragging) _end();
        },
        onDoubleTap: widget.onReset,
        child: SizedBox(
          width: SplitHandle.width,
          height: double.infinity,
          child: Center(
            child: Container(
                width: lit ? 3 : 1,
                color: lit ? scheme.primary : scheme.outlineVariant),
          ),
        ),
      ),
    );
  }
}
