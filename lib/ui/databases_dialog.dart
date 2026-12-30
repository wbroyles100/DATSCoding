import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/db/database.dart';
import '../core/db/sql_check.dart';
import 'common.dart';

/// The connections that chats may use.
class DatabasesDialog extends StatelessWidget {
  const DatabasesDialog(this.databases, {super.key});
  final Databases databases;

  void _edit(BuildContext context, DbConnection? c) => showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ConnectionDialog(databases, c));

  Future<void> _remove(BuildContext context, DbConnection c) async {
    if (!await confirm(context, 'Remove "${c.name}"?',
        'The database itself stays as it is.', 'Remove')) {
      return;
    }
    try {
      databases.remove(c);
    } on DbException catch (e) {
      if (context.mounted) showMessage(context, e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    return ListenableBuilder(
      listenable: databases,
      builder: (context, _) => AlertDialog(
        title: const Text('Databases'),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 8,
                children: [
                  if (databases.problem != null)
                    Text(databases.problem!,
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.error))
                  else if (databases.all.isEmpty)
                    const Text('Add a connection to PostgreSQL or SQL Server, '
                        'and chats can look at its tables and run queries.'),
                  for (final c in databases.all)
                    Row(children: [
                      const Icon(Icons.storage_outlined, size: 18),
                      const SizedBox(width: 10),
                      Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                            Text(c.name),
                            Text('${c.product}, ${c.database} on ${c.place}',
                                style: small),
                            Text(
                                switch ((c.local, c.claude)) {
                                  (true, true) => 'For local and Claude chats',
                                  (true, false) => 'For local chats',
                                  (false, true) => 'For Claude chats',
                                  _ => 'Not used by any chat',
                                },
                                style: small),
                          ])),
                      IconButton(
                          tooltip: 'Edit ${c.name}',
                          onPressed: () => _edit(context, c),
                          icon: const Icon(Icons.edit_outlined, size: 18)),
                      IconButton(
                          tooltip: 'Remove ${c.name}',
                          onPressed: () => _remove(context, c),
                          icon: const Icon(Icons.delete_outline, size: 18)),
                    ]),
                  Text(
                      'A query that only reads runs at once. Anything that may '
                      'change data asks you first, every time. The safest is '
                      'a database user that may only read.',
                      style: small),
                ]),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Close')),
          if (databases.problem == null)
            FilledButton(
                onPressed: () => _edit(context, null),
                child: const Text('Add')),
        ],
      ),
    );
  }
}

/// Adds or edits one connection.
class ConnectionDialog extends StatefulWidget {
  const ConnectionDialog(this.databases, this.old, {super.key});
  final Databases databases;
  final DbConnection? old;
  @override
  State<ConnectionDialog> createState() => _ConnectionDialogState();
}

class _ConnectionDialogState extends State<ConnectionDialog> {
  late final _old = widget.old;
  late var _dialect = _old?.dialect ?? SqlDialect.postgres;
  late final _name = TextEditingController(text: _old?.name);
  late final _server = TextEditingController(text: _old?.server);
  late final _port = TextEditingController(
      text: _old == null
          ? '${DbConnection.defaultPort(_dialect)}'
          : '${_old.port ?? ''}');
  late final _database = TextEditingController(text: _old?.database);
  late final _user = TextEditingController(text: _old?.user);
  final _password = TextEditingController();
  late bool _windows = _old?.windowsSignIn ?? false;
  late bool _encrypt = _old?.encrypt ?? true;
  late bool _trust = _old?.trustCertificate ?? false;
  late bool _local = _old?.local ?? true;
  late bool _claude = _old?.claude ?? false;
  String? _error;
  String? _good;
  Completer<void>? _testing;

  bool get _sqlServer => _dialect == SqlDialect.sqlServer;
  bool get _keeps => _old != null && widget.databases.hasPassword(_old);

  @override
  void dispose() {
    if (!(_testing?.isCompleted ?? true)) _testing!.complete();
    for (final c in [_name, _server, _port, _database, _user, _password]) {
      c.dispose();
    }
    super.dispose();
  }

  void _setType(SqlDialect d) => setState(() {
        if (_port.text == '${DbConnection.defaultPort(_dialect)}' ||
            _port.text.isEmpty) {
          _port.text = '${DbConnection.defaultPort(d)}';
        }
        _dialect = d;
      });

  /// An instance is found by its name, without a port.
  void _serverChanged(String s) {
    if (_sqlServer &&
        s.contains(r'\') &&
        _port.text == '${DbConnection.defaultPort(_dialect)}') {
      _port.clear();
    }
  }

  DbConnection _read() {
    var server = _server.text.trim();
    var port = _port.text.trim();
    // Also as other programs write it: "server,1433" and "server:5432".
    final m = RegExp(_sqlServer ? r'^(?:tcp:)?([^,]+?)\s*(?:,\s*(\d+))?$' : r'^([^:]+):(\d+)$',
            caseSensitive: false)
        .firstMatch(server);
    if (m != null) {
      server = m[1]!;
      port = m[2] ?? port;
    }
    final number = int.tryParse(port);
    final instance = _sqlServer && (server.contains(r'\'));
    String? missing;
    if (_name.text.trim().isEmpty) missing = 'Name';
    if (server.isEmpty) missing ??= 'Server';
    if (_database.text.trim().isEmpty) missing ??= 'Database';
    if (!(_sqlServer && _windows) && _user.text.trim().isEmpty) {
      missing ??= 'User';
    }
    if (missing != null) throw DbException('"$missing" is empty.');
    if (port.isEmpty ? !instance : number == null || number < 1 || number > 65535) {
      throw DbException('"Port" must be a number, such as '
          '${DbConnection.defaultPort(_dialect)}.');
    }
    return DbConnection(
      name: _name.text.trim(),
      dialect: _dialect,
      server: server,
      port: number,
      database: _database.text.trim(),
      windowsSignIn: _sqlServer && _windows,
      user: _sqlServer && _windows ? '' : _user.text.trim(),
      encrypt: _encrypt,
      trustCertificate: _encrypt && _trust,
      local: _local,
      claude: _claude,
    );
  }

  void _say({String? error, String? good}) => setState(() {
        _error = error;
        _good = good;
      });

  Future<void> _test() async {
    final DbConnection c;
    try {
      c = _read();
    } on DbException catch (e) {
      return _say(error: e.message);
    }
    final cancel = Completer<void>();
    _testing = cancel;
    _say();
    String? error;
    String? good;
    try {
      final r = await widget.databases.run(
          c,
          DbRequest([_sqlServer ? 'SELECT @@VERSION' : 'SELECT version()'],
              read: true, cancel: cancel.future),
          password: _password.text.isEmpty && _keeps ? null : _password.text,
          saved: _old);
      final version = r.tables.first.rows.first.first ?? '';
      good = 'It works. ${version.split('\n').first.split(' (').first.trim()}';
    } on DbException catch (e) {
      error = e.message;
    }
    if (!mounted) return;
    _testing = null;
    _say(error: error, good: good);
  }

  void _save() {
    try {
      final c = _read();
      widget.databases.put(c,
          old: _old,
          password:
              _password.text.isEmpty && _keeps ? null : _password.text);
      Navigator.pop(context);
    } on DbException catch (e) {
      _say(error: e.message);
    }
  }

  Widget _field(TextEditingController c, String label,
          {String? hint, bool hidden = false, ValueChanged<String>? onChanged}) =>
      TextField(
          controller: c,
          obscureText: hidden,
          enableSuggestions: !hidden,
          autocorrect: false,
          onChanged: onChanged,
          decoration: InputDecoration(
              isDense: true,
              border: const OutlineInputBorder(),
              labelText: label,
              hintText: hint));

  Widget _check(String title, bool value, ValueChanged<bool>? onChanged,
          [String? note]) =>
      CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          dense: true,
          title: Text(title, style: Theme.of(context).textTheme.bodyMedium),
          subtitle: note == null ? null : Text(note),
          value: value,
          onChanged:
              onChanged == null ? null : (v) => setState(() => onChanged(v!)));

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final password = !(_sqlServer && _windows);
    return AlertDialog(
      title: Text(_old == null ? 'Add a database' : 'Edit ${_old.name}'),
      content: SizedBox(
        width: 520,
        // What Test says stays in sight, below the part that scrolls.
        child: Column(mainAxisSize: MainAxisSize.min, spacing: 8, children: [
          Flexible(child: SingleChildScrollView(
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 12,
              children: [
                const SizedBox(height: 0),
                _field(_name, 'Name', hint: 'What chats call it, such as Shop'),
                DropdownButtonFormField<SqlDialect>(
                  initialValue: _dialect,
                  decoration: const InputDecoration(
                      isDense: true,
                      border: OutlineInputBorder(),
                      labelText: 'Type'),
                  items: const [
                    DropdownMenuItem(
                        value: SqlDialect.postgres, child: Text('PostgreSQL')),
                    DropdownMenuItem(
                        value: SqlDialect.sqlServer,
                        child: Text('Microsoft SQL Server')),
                  ],
                  onChanged: (v) => _setType(v!),
                ),
                Row(spacing: 12, children: [
                  Expanded(
                      flex: 3,
                      child: _field(_server, 'Server',
                          hint: _sqlServer
                              ? r'Name, IP address, or server\instance'
                              : 'Name or IP address',
                          onChanged: _serverChanged)),
                  Expanded(child: _field(_port, 'Port')),
                ]),
                _field(_database, 'Database'),
                if (_sqlServer)
                  DropdownButtonFormField<bool>(
                    initialValue: _windows,
                    decoration: const InputDecoration(
                        isDense: true,
                        border: OutlineInputBorder(),
                        labelText: 'Sign-in'),
                    items: const [
                      DropdownMenuItem(
                          value: false, child: Text('User name and password')),
                      DropdownMenuItem(
                          value: true, child: Text('Your Windows account')),
                    ],
                    onChanged: (v) => setState(() => _windows = v!),
                  ),
                if (password)
                  Row(spacing: 12, children: [
                    Expanded(child: _field(_user, 'User')),
                    Expanded(
                        child: _field(_password, 'Password',
                            hidden: true,
                            hint: _keeps ? 'Saved. Empty keeps it' : null)),
                  ]),
                Column(children: [
                  _check(
                      'Encrypt the connection',
                      _encrypt,
                      (v) => _encrypt = v,
                      _encrypt
                          ? null
                          : 'Others on the network can read the data and may '
                              'get the password.'),
                  _check(
                      'Trust server certificate',
                      _encrypt && _trust,
                      _encrypt ? (v) => _trust = v : null,
                      _trust && _encrypt
                          ? 'The server is not checked. Another PC could pose '
                              'as it and get the password.'
                          : 'Needed when the server made its own certificate.'),
                  _check('Local model chats may use this', _local,
                      (v) => _local = v),
                  _check('Claude chats may use this', _claude,
                      (v) => _claude = v,
                      'Claude chats send what they read to Anthropic.'),
                ]),
              ]),
          )),
          if (_testing != null) const LinearProgressIndicator(),
          if (_error != null)
            Align(
                alignment: Alignment.centerLeft,
                child: SelectableText(_error!,
                    style: TextStyle(color: scheme.error))),
          if (_good != null)
            Align(
                alignment: Alignment.centerLeft,
                child: SelectableText(_good!)),
        ]),
      ),
      actions: [
        _testing == null
            ? TextButton(onPressed: _test, child: const Text('Test'))
            : TextButton(
                onPressed: () {
                  if (!_testing!.isCompleted) _testing!.complete();
                },
                child: const Text('Stop')),
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel')),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
