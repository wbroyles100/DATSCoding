import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:material_ui/material_ui.dart';

import 'common.dart';

/// Text from a model, with its formatting.
class Markdown extends StatelessWidget {
  const Markdown(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return MarkdownBody(
      data: text,
      selectable: true,
      // Never fetched: replies must not cause network traffic.
      imageBuilder: (uri, title, alt) => Text('[image: ${alt ?? uri}]'),
      styleSheet: MarkdownStyleSheet(
        code: mono.copyWith(backgroundColor: scheme.surfaceContainerHighest),
        codeblockDecoration: BoxDecoration(
            color: scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(6)),
      ),
    );
  }
}
