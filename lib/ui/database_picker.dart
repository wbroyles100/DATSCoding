import 'package:material_ui/material_ui.dart';

import '../core/db/database.dart';
import 'databases_dialog.dart';

/// Which database the chats work with. The choice is the same in every tab;
/// [claude] only decides what is said about it here.
class DatabasePicker extends StatelessWidget {
  const DatabasePicker(this.databases, {required this.claude, super.key});
  final Databases databases;
  final bool claude;

  void _manage(BuildContext context) => showDialog<void>(
      context: context, builder: (_) => DatabasesDialog(databases));

  void _edit(BuildContext context, DbConnection? c) => showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ConnectionDialog(databases, c));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: databases, builder: (context, _) => _build(context));

  Widget _build(BuildContext context) {
    const compact = ButtonStyle(
        visualDensity: VisualDensity.compact,
        padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 8)));
    if (databases.all.isEmpty) {
      return TextButton.icon(
          style: compact,
          onPressed: () => databases.problem == null
              ? _edit(context, null)
              : _manage(context),
          icon: const Icon(Icons.storage_outlined, size: 16),
          label: const Text('Add database'));
    }
    final chosen = databases.chosen;
    final using = databases.inUse;
    Widget entry(String label, bool selected, VoidCallback onPressed) =>
        MenuItemButton(
            leadingIcon: Icon(selected ? Icons.check : null, size: 16),
            onPressed: onPressed,
            child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 320),
                child: Text(label, overflow: TextOverflow.ellipsis)));
    final kind = claude ? 'Claude' : 'local model';
    return Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
      Row(mainAxisSize: MainAxisSize.min, children: [
        const Icon(Icons.storage_outlined, size: 16),
        const SizedBox(width: 6),
        const Text('Database'),
        const SizedBox(width: 4),
        Flexible(
          child: MenuAnchor(
            menuChildren: [
              entry('None', using.isEmpty,
                  () => databases.choose(Databases.none)),
              for (final c in databases.all)
                entry('${c.name} (${c.product})', c == chosen,
                    () => databases.chooseOne(c)),
              if (databases.all.length > 1)
                entry('All', using.length > 1,
                    () => databases.choose(Databases.every)),
              const Divider(height: 8),
              entry('Manage databases…', false, () => _manage(context)),
            ],
            builder: (context, menu, _) => Tooltip(
              message: 'The database for all open chats',
              child: TextButton(
                key: const ValueKey('database'),
                style: compact,
                onPressed: () => menu.isOpen ? menu.close() : menu.open(),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Flexible(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 200),
                      child: Text(
                          chosen?.name ?? (using.isEmpty ? 'None' : 'All'),
                          overflow: TextOverflow.ellipsis),
                    ),
                  ),
                  const Icon(Icons.arrow_drop_down, size: 18),
                ]),
              ),
            ),
          ),
        ),
      ]),
      if (using.isNotEmpty && databases.allowed(claude: claude).isEmpty)
        Row(mainAxisSize: MainAxisSize.min, children: [
          Flexible(
            child: Text('Not allowed for $kind chats',
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
          TextButton(
              style: compact,
              onPressed: () =>
                  chosen == null ? _manage(context) : _edit(context, chosen),
              child: const Text('Change')),
        ]),
    ]);
  }
}
