import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'dpapi.dart' as dpapi;
import 'postgres.dart';
import 'sql_check.dart';
import 'sql_server.dart';

/// A saved connection. Its password is kept apart, see [Databases.passwordOf].
class DbConnection {
  const DbConnection({
    required this.name,
    required this.dialect,
    required this.server,
    this.port,
    required this.database,
    this.windowsSignIn = false,
    this.user = '',
    this.encrypt = true,
    this.trustCertificate = false,
    this.local = true,
    this.claude = false,
  });

  final String name;
  final SqlDialect dialect;

  /// For SQL Server also "server\instance".
  final String server;

  /// Null finds an instance of SQL Server by its name.
  final int? port;
  final String database;

  /// SQL Server only: signs in as the Windows user, without a password.
  final bool windowsSignIn;
  final String user;
  final bool encrypt;
  final bool trustCertificate;

  /// Which chats may use it.
  final bool local;
  final bool claude;

  String get product =>
      dialect == SqlDialect.postgres ? 'PostgreSQL' : 'SQL Server';
  String get place => port == null ? server : '$server, port $port';

  static int defaultPort(SqlDialect d) =>
      d == SqlDialect.postgres ? 5432 : 1433;

  Map<String, dynamic> _toJson(_Kept kept) => {
        'id': kept.id,
        'name': name,
        'type': dialect.name,
        'server': server,
        'port': port,
        'database': database,
        'windowsSignIn': windowsSignIn,
        'user': user,
        'password': kept.password,
        'encrypt': encrypt,
        'trustCertificate': trustCertificate,
        'local': local,
        'claude': claude,
      };

  static DbConnection _fromJson(Map<String, dynamic> j) => DbConnection(
        name: j['name'] as String,
        dialect: SqlDialect.values.byName(j['type'] as String),
        server: j['server'] as String,
        port: j['port'] as int?,
        database: j['database'] as String,
        windowsSignIn: j['windowsSignIn'] == true,
        user: j['user'] as String,
        // Anything unclear gets the safer value.
        encrypt: j['encrypt'] != false,
        trustCertificate: j['trustCertificate'] == true,
        local: j['local'] == true,
        claude: j['claude'] == true,
      );
}

/// What to run on a database.
class DbRequest {
  const DbRequest(
    this.sql, {
    required this.read,
    this.maxRows = 200,
    this.timeout = const Duration(seconds: 30),
    this.cancel,
  });

  /// Several only for reads: each is one query.
  final List<String> sql;

  /// Reads run in a way that cannot keep a change.
  final bool read;
  final int maxRows;
  final Duration timeout;
  final Future<void>? cancel;
}

/// Rows as text. Null is NULL.
class DbTable {
  DbTable(this.columns, this.rows, {this.more = false});
  final List<String> columns;
  final List<List<String?>> rows;

  /// There were more rows than asked for.
  final bool more;
}

class DbResult {
  DbResult(this.tables, {this.affected, this.note = ''});
  final List<DbTable> tables;

  /// Rows that a change touched, when the server says so.
  final int? affected;
  final String note;
}

/// A problem in plain words. It never holds a password.
class DbException implements Exception {
  DbException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// PostgreSQL leaves out the full stop.
String asSentence(String s) =>
    RegExp(r'[.!?:]$').hasMatch(s.trim()) ? s.trim() : '${s.trim()}.';

/// Said when a change was sent but no answer came.
const unknownOutcome = 'It is not known whether the change was made. Look at '
    'the data before you run it again.';

/// What is not part of a [DbConnection]. The id stays when the name changes.
typedef _Kept = ({String id, String? password});

typedef DbRun = Future<DbResult> Function(
    DbConnection connection, String password, DbRequest request);

/// The saved connections of this PC's user, and the way to use them.
class Databases extends ChangeNotifier {
  Databases(this.file, {this._run}) {
    _load();
  }

  final File file;
  final DbRun? _run;
  final _sqlServer = SqlServerHelpers();
  final List<DbConnection> _all = [];
  final Map<DbConnection, _Kept> _kept = {};

  static const none = 'none';
  static const every = 'all';
  String? _choice;

  /// Why the saved connections cannot be read. They are not replaced then.
  String? problem;

  List<DbConnection> get all => List.unmodifiable(_all);

  /// The user's choice for the open folder, to be saved: [none], [every], the
  /// id of a connection, or null when there was none yet.
  String? get choice => _choice;

  /// The connections that the user chose for the chats.
  List<DbConnection> get inUse => switch (_choice) {
        none => const [],
        null || every => all,
        final id => [for (final c in _all) if (_kept[c]!.id == id) c],
      };

  /// The chosen one, if it is only one.
  DbConnection? get chosen => inUse.length == 1 ? inUse.single : null;

  void choose(String? choice) {
    _choice = choice;
    _settle();
    notifyListeners();
  }

  void chooseOne(DbConnection c) => choose(_kept[c]!.id);

  /// Keeps the choice to something that exists. When the chosen connection is
  /// removed, no other takes its place.
  void _settle() {
    if (problem != null) return;
    if (_all.isEmpty) {
      _choice = null;
    } else if (_choice == null) {
      if (_all.length == 1) _choice = _kept[_all.single]!.id;
    } else if (_choice != none && inUse.isEmpty) {
      _choice = none;
    }
  }

  static bool _permits(DbConnection c, bool claude) =>
      claude ? c.claude : c.local;

  /// Those that a kind of chat may use now: chosen, and permitted in the
  /// settings of the connection.
  List<DbConnection> allowed({required bool claude}) =>
      [for (final c in inUse) if (_permits(c, claude)) c];

  /// Whether a kind of chat may use [c], whatever is chosen.
  bool permits(DbConnection c, {required bool claude}) =>
      _all.contains(c) && _permits(c, claude);

  /// Whether a kind of chat could use any, if it was chosen.
  bool anyFor({required bool claude}) =>
      _all.any((c) => _permits(c, claude));

  /// What a model is told about the choice.
  String describeChoice({required bool claude}) {
    final now = allowed(claude: claude);
    String list() => now.map((c) => '"${c.name}" (${c.product})').join(', ');
    if (inUse.isEmpty) {
      return 'No database is chosen now, so the database tools cannot be '
          'used. The user can choose one below the message box.';
    }
    if (now.isEmpty) {
      return 'The chosen database is not allowed for '
          '${claude ? 'Claude' : 'local model'} chats, so the database tools '
          'cannot be used. The user can change that below the message box.';
    }
    return chosen == null
        ? 'The databases to work with are: ${list()}.'
        : 'The user chose the database ${list()}. Only this one can be used '
            'now.';
  }

  void _load() {
    if (!file.existsSync()) return;
    try {
      final j = jsonDecode(file.readAsStringSync()) as Map;
      for (final c in j['connections'] as List) {
        final m = (c as Map).cast<String, dynamic>();
        final connection = DbConnection._fromJson(m);
        _all.add(connection);
        _kept[connection] = (
          // The first version had no ids. The name it had then does as well.
          id: m['id'] as String? ?? connection.name,
          password: m['password'] as String?,
        );
      }
      _settle();
    } catch (_) {
      // Without the error: it could quote the file.
      _all.clear();
      _kept.clear();
      problem = 'The saved connections in ${file.path} cannot be read.';
    }
  }

  void _save() {
    if (problem != null) throw DbException(problem!);
    try {
      file.parent.createSync(recursive: true);
      final tmp = File('${file.path}.tmp')
        ..writeAsStringSync(
            const JsonEncoder.withIndent('  ').convert({
              'connections': [
                for (final c in _all) c._toJson(_kept[c]!),
              ],
            }),
            flush: true);
      tmp.renameSync(file.path);
    } on FileSystemException catch (e) {
      throw DbException('The connections could not be saved: '
          '${e.osError?.message ?? e.message}');
    }
  }

  /// Adds [fresh], or puts it in the place of [old]. Without a [password] the
  /// one of [old] stays.
  void put(DbConnection fresh, {DbConnection? old, String? password}) {
    if (_all.any((c) =>
        c != old && c.name.toLowerCase() == fresh.name.toLowerCase())) {
      throw DbException('There is already a connection with this name.');
    }
    final before = [..._all];
    final passwords = {..._kept};
    var kept = old == null ? null : _kept[old]?.password;
    if (fresh.windowsSignIn) {
      kept = null;
    } else if (password != null) {
      kept = dpapi.protect(password);
      if (kept == null) {
        throw DbException('Windows could not encrypt the password, so nothing '
            'was saved.');
      }
    }
    final id = _kept[old]?.id ??
        List.generate(3, (_) => Random.secure().nextInt(1 << 32)).join('-');
    final i = old == null ? -1 : _all.indexOf(old);
    i < 0 ? _all.add(fresh) : _all[i] = fresh;
    _kept
      ..remove(old)
      ..[fresh] = (id: id, password: kept);
    _keep(before, passwords);
  }

  void remove(DbConnection c) {
    final before = [..._all];
    final passwords = {..._kept};
    _all.remove(c);
    _kept.remove(c);
    _keep(before, passwords);
  }

  void _keep(List<DbConnection> before, Map<DbConnection, _Kept> passwords) {
    try {
      _save();
    } on DbException {
      _all
        ..clear()
        ..addAll(before);
      _kept
        ..clear()
        ..addAll(passwords);
      rethrow;
    }
    _settle();
    notifyListeners();
  }

  bool hasPassword(DbConnection c) => _kept[c]?.password != null;

  String _password(DbConnection c) {
    if (c.windowsSignIn) return '';
    final saved = _kept[c]?.password;
    if (saved == null) return '';
    return dpapi.unprotect(saved) ??
        (throw DbException('The saved password of "${c.name}" cannot be read '
            'by this Windows user on this PC. Enter it again in Databases.'));
  }

  /// Runs [request]. [password] is for a connection that is not saved yet;
  /// without it, the saved one of [saved] or [c] is used.
  Future<DbResult> run(DbConnection c, DbRequest request,
      {String? password, DbConnection? saved}) async {
    final secret = password ?? _password(saved ?? c);
    try {
      final run = _run;
      if (run != null) return await run(c, secret, request);
      return await (c.dialect == SqlDialect.postgres
          ? runPostgres(c, secret, request)
          : _sqlServer.run(c, secret, request));
    } on DbException catch (e) {
      // Servers do not repeat passwords, but nothing here relies on that.
      throw DbException(secret.length < 4
          ? e.message
          : e.message.replaceAll(secret, '•••'));
    }
  }

  /// Ends the programs that this started.
  void close() => _sqlServer.close();
}

/// Text for problems that both kinds of servers have.
abstract final class DbProblem {
  static String notFound(DbConnection c) =>
      'There is no server named "${c.server}" on the network. Check the name '
      'in "Server", or enter its IP address.';
  static String noAnswer(DbConnection c) =>
      '"${c.server}" does not answer${c.port == null ? '' : ' on port ${c.port}'}. '
      'Check "Server" and "Port". Otherwise the server is off, a firewall '
      'blocks the port, or the database program does not accept connections '
      'from other PCs.';
  static const hungUp = 'The server ended the connection while signing in. '
      'Check "Port", or look in the log of the server.';
  static const certificate =
      'This PC does not trust the certificate of the server, or it was made for '
      'another name than the one in "Server". Nothing was sent. Ask who runs '
      'the server about it. Or, if you are sure it is the right server, turn on "Trust server certificate".';
  static const noEncryption =
      'The server does not offer encryption, so nothing was sent. Turn it on '
      'at the server. Or, on a network you trust, turn off "Encrypt the '
      'connection".';
  static const wrongUser = 'The server refused the user name or password. '
      'Check "User" and "Password".';
  static String noDatabase(DbConnection c) =>
      'The server has no database "${c.database}", or this user may not open '
      'it. Check "Database".';
}
