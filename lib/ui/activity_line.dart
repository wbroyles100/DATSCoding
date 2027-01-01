import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/animations.dart';
import '../core/chat.dart';
import 'common.dart';

/// One line that says what a chat is doing while it works. It looks a few times
/// a second and draws only itself.
class ActivityLine extends StatefulWidget {
  const ActivityLine(this.chat, {super.key});
  final ChatSession chat;

  @override
  State<ActivityLine> createState() => _ActivityLineState();
}

class _ActivityLineState extends State<ActivityLine> {
  Timer? _timer;
  int _tick = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _timer?.cancel();
    // A tab in the background draws nothing.
    _timer = TickerMode.valuesOf(context).enabled
        ? Timer.periodic(const Duration(milliseconds: 400),
            (_) => setState(() => _tick++))
        : null;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final work = widget.chat.work;
    final waiting = widget.chat.waiting;
    final doing = waiting
        ? 'Waiting for your answer'
        : '${work.doing.isEmpty ? 'Working' : work.doing}…';
    final quiet = waiting ? '' : work.quiet;
    final detail = waiting ? '' : quiet.isEmpty ? work.detail : quiet;
    final small = TextStyle(color: scheme.outline, fontSize: 12);
    final moves = windowsAnimates && !MediaQuery.disableAnimationsOf(context);
    return Semantics(
      // Read out when it does something else, not every second.
      liveRegion: true,
      label: quiet.isEmpty ? doing : '$doing No news for a while.',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
        child: Row(children: [
          SizedBox(
            width: 30,
            child: waiting
                ? Icon(Icons.front_hand_outlined,
                    size: 14, color: scheme.primary)
                : Row(spacing: 3, children: [
                    for (var i = 0; i < 3; i++)
                      Container(
                        width: 5,
                        height: 5,
                        decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: !moves || _tick % 3 == i
                                ? scheme.primary
                                : scheme.outlineVariant),
                      ),
                  ]),
          ),
          Flexible(
              flex: 3,
              child: Text(doing,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13))),
          if (!waiting)
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Text(
                  [if (work.amount.isNotEmpty) work.amount, work.time]
                      .join('   '),
                  style: small),
            ),
          if (detail.isNotEmpty) ...[
            const SizedBox(width: 16),
            Flexible(
                flex: 2,
                child: Text(detail,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: quiet.isEmpty
                        ? mono.copyWith(fontSize: 11.5, color: scheme.outline)
                        : small)),
          ],
        ]),
      ),
    );
  }
}
