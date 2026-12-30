import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

class TabInfo {
  const TabInfo(this.label, {required this.name, String? tooltip, this.mark})
      : tooltip = tooltip ?? name;
  final String label;

  /// Names the tab's close button.
  final String name;
  final String tooltip;

  /// A small sign before the label.
  final IconData? mark;
}

/// A row of tabs with close buttons.
class TabStrip<T extends Object> extends StatefulWidget {
  const TabStrip(
      {required this.tabs,
      required this.active,
      required this.info,
      required this.onSelect,
      required this.onClose,
      super.key});
  final List<T> tabs;
  final T? active;
  final TabInfo Function(int index, T tab) info;
  final void Function(T tab) onSelect;
  final void Function(T tab) onClose;

  @override
  State<TabStrip<T>> createState() => _TabStripState<T>();
}

class _TabStripState<T extends Object> extends State<TabStrip<T>> {
  final _scroll = ScrollController();
  final _activeKey = GlobalKey();
  T? _seen;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Lets a plain mouse wheel move the tabs sideways.
  void _wheel(PointerSignalEvent e) {
    if (e is! PointerScrollEvent || !_scroll.hasClients) return;
    GestureBinding.instance.pointerSignalResolver.register(e, (_) {
      final d = e.scrollDelta.dy != 0 ? e.scrollDelta.dy : e.scrollDelta.dx;
      _scroll.jumpTo(
          (_scroll.offset + d).clamp(0, _scroll.position.maxScrollExtent));
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_seen != widget.active) {
      _seen = widget.active;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final c = _activeKey.currentContext;
        if (c == null || !c.mounted) return;
        for (final edge in [
          ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
          ScrollPositionAlignmentPolicy.keepVisibleAtStart,
        ]) {
          Scrollable.ensureVisible(c, alignmentPolicy: edge);
        }
      });
    }
    return Listener(
      onPointerSignal: _wheel,
      child: Align(
        alignment: Alignment.centerLeft,
        child: SingleChildScrollView(
          controller: _scroll,
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            for (final (i, t) in widget.tabs.indexed)
              KeyedSubtree(
                key: t == widget.active ? _activeKey : ObjectKey(t),
                child: _tab(context, t, widget.info(i, t)),
              ),
          ]),
        ),
      ),
    );
  }

  Widget _tab(BuildContext context, T tab, TabInfo info) {
    final scheme = Theme.of(context).colorScheme;
    final active = tab == widget.active;
    return Tooltip(
      message: info.tooltip,
      waitDuration: const Duration(milliseconds: 500),
      child: GestureDetector(
        onTertiaryTapUp: (_) => widget.onClose(tab),
        child: Material(
          color: active ? scheme.secondaryContainer : Colors.transparent,
          child: InkWell(
            canRequestFocus: false,
            onTap: () => widget.onSelect(tab),
            child: Container(
              height: 36,
              padding: const EdgeInsets.only(left: 12, right: 2),
              decoration: BoxDecoration(
                  border: Border(
                      right: BorderSide(color: scheme.outlineVariant),
                      bottom: BorderSide(
                          width: 2,
                          color:
                              active ? scheme.primary : Colors.transparent))),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (info.mark != null) ...[
                  Icon(info.mark,
                      size: info.mark == Icons.circle ? 8 : 14,
                      color: scheme.primary),
                  const SizedBox(width: 6),
                ],
                ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 220),
                    child: Text(info.label,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13))),
                IconButton(
                    key: ValueKey('close ${info.name}'),
                    iconSize: 14,
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints.tightFor(width: 26, height: 26),
                    onPressed: () => widget.onClose(tab),
                    icon: Icon(Icons.close,
                        semanticLabel: 'Close ${info.name}')),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
