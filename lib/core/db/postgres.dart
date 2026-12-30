import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:postgres/postgres.dart' as pg;

import 'database.dart';
import 'sql_check.dart';

/// How long the server gets to end a query that was cancelled.
const _patience = Duration(seconds: 5);
const _connectTime = Duration(seconds: 10);

/// Runs a request on a connection of its own, so that nothing is left over
/// from the last one, and a network that went away does not matter.
Future<DbResult> runPostgres(
    DbConnection c, String password, DbRequest request) async {
  var stopped = false;
  var over = false;
  final stop = Completer<String>();
  void end(String why) {
    if (!stop.isCompleted) stop.complete(why);
  }

  unawaited(request.cancel?.then((_) => end('user')));
  pg.Connection? db;
  Timer? timer;
  try {
    final opening = _open(c, password);
    await Future.any([opening, stop.future]);
    if (stop.isCompleted) {
      unawaited(opening.then((d) => d.close(force: true), onError: (_) {}));
      throw DbException('Stopped before anything was run.');
    }
    db = await opening;
    final pid = (await db.execute('SELECT pg_backend_pid()::text',
            queryMode: pg.QueryMode.simple))
        .first
        .first;
    final work = request.read ? _read(db, request) : _change(db, request);
    timer = Timer(request.timeout, () => end('time'));
    final open = db;
    unawaited(stop.future.then((_) async {
      if (over) return;
      stopped = true;
      // If this does not get through, closing ends at least the waiting.
      final force = Timer(_patience, () => open.close(force: true));
      unawaited(work.then((_) {}, onError: (_) {}).then((_) => force.cancel()));
      try {
        final second = await _open(c, password);
        if (!over) {
          await second.execute('SELECT pg_cancel_backend($pid)',
              queryMode: pg.QueryMode.simple);
        }
        await second.close();
      } catch (_) {
        // [force] takes care of it.
      }
    }));
    return await work;
  } on DbException {
    rethrow;
  } catch (e) {
    if (db == null) throw DbException(_connectProblem(c, e));
    throw DbException(_problem(request, e,
        stopped ? (await stop.future == 'user' ? 'user' : 'time') : null));
  } finally {
    over = true;
    timer?.cancel();
    unawaited(db?.close(force: true));
  }
}

Future<pg.Connection> _open(DbConnection c, String password) =>
    pg.Connection.open(
      pg.Endpoint(
          host: c.server,
          port: c.port ?? DbConnection.defaultPort(c.dialect),
          database: c.database,
          username: c.user,
          password: password),
      settings: pg.ConnectionSettings(
        applicationName: 'DATS Coding',
        connectTimeout: _connectTime,
        // The package never goes on without encryption by itself.
        sslMode: !c.encrypt
            ? pg.SslMode.disable
            : c.trustCertificate
                ? pg.SslMode.require
                : pg.SslMode.verifyFull,
        typeRegistry: _AsText(),
      ),
    );

/// Leaves values as the server wrote them when they came as text.
class _AsText extends pg.TypeRegistry {
  @override
  FutureOr<Object?> decode(pg.EncodedValue value, pg.CodecContext context) {
    final bytes = value.bytes;
    return bytes == null || value.isBinary
        ? super.decode(value, context)
        : utf8.decode(bytes, allowMalformed: true);
  }
}

/// Cursors stop at the limit, and give values as the server's own text.
Future<DbTable> _cursor(pg.TxSession tx, String sql, DbRequest r, int n) async {
  // The extended protocol refuses more than one statement.
  await tx.execute(pg.Sql('DECLARE app_$n NO SCROLL CURSOR FOR $sql'),
      queryMode: pg.QueryMode.extended);
  final rows = await tx.execute('FETCH FORWARD ${r.maxRows + 1} FROM app_$n',
      queryMode: pg.QueryMode.simple);
  return _table(rows, r.maxRows);
}

Future<DbResult> _read(pg.Connection db, DbRequest r) => db.runTx(
      settings: pg.TransactionSettings(
          accessMode: pg.AccessMode.readOnly),
      (tx) async {
        await _prepare(tx, r, 'LOCAL');
        final tables = <DbTable>[];
        for (final (i, sql) in r.sql.indexed) {
          final one = singleStatement(sql, SqlDialect.postgres);
          if (one == null) throw DbException('This is not one single query.');
          tables.add(!isPlainSelect(one, SqlDialect.postgres)
              ? _table(
                  await tx.execute(pg.Sql(one),
                      queryMode: pg.QueryMode.extended),
                  r.maxRows)
              : await _cursor(tx, one, r, i));
        }
        return DbResult(tables);
      },
    );

Future<DbResult> _change(pg.Connection db, DbRequest r) async {
  final statements = splitStatements(r.sql.single, SqlDialect.postgres);
  await _prepare(db, r, 'SESSION');
  if (statements.length == 1 &&
      needsNoTransaction(statements.first, SqlDialect.postgres)) {
    final done = await db.execute(pg.Sql(statements.first),
        queryMode: pg.QueryMode.extended);
    return DbResult([if (done.schema.columns.isNotEmpty) _table(done, r.maxRows)],
        affected: done.affectedRows);
  }
  return db.runTx((tx) async {
    final tables = <DbTable>[];
    int? affected;
    for (final (i, sql) in statements.indexed) {
      if (isPlainSelect(sql, SqlDialect.postgres)) {
        tables.add(await _cursor(tx, sql, r, i));
        // Functions in it may change something for every row.
        await tx.execute('MOVE FORWARD ALL FROM app_$i',
            queryMode: pg.QueryMode.simple);
        continue;
      }
      final done =
          await tx.execute(pg.Sql(sql), queryMode: pg.QueryMode.extended);
      affected = (affected ?? 0) + done.affectedRows;
      if (done.schema.columns.isNotEmpty) tables.add(_table(done, r.maxRows));
    }
    return DbResult(tables, affected: affected);
  });
}

/// The time limit is also set at the server, in case it cannot be reached
/// again. Strings are read the way the check read them.
Future<void> _prepare(pg.Session s, DbRequest r, String scope) => s.execute(
    'SET $scope statement_timeout = ${r.timeout.inMilliseconds + 2000}; '
    'SET $scope standard_conforming_strings = on',
    queryMode: pg.QueryMode.simple);

DbTable _table(pg.Result r, int maxRows) => DbTable(
      [for (final c in r.schema.columns) c.columnName ?? ''],
      [
        for (final row in r.take(maxRows)) [for (final v in row) _value(v)],
      ],
      more: r.length > maxRows,
    );

String? _value(Object? v) => switch (v) {
      null => null,
      String() => v,
      pg.UndecodedBytes(isBinary: false) => v.asString,
      pg.UndecodedBytes() || List<int>() => _bytes(
          v is pg.UndecodedBytes ? v.bytes : v as List<int>,
          readable: v is pg.UndecodedBytes),
      DateTime() => v
          .toIso8601String()
          .replaceFirst('T', ' ')
          .replaceFirst(RegExp(r'\.0+(?=Z?$)'), ''),
      List() || Map() => jsonEncode(v, toEncodable: (o) => _value(o)),
      _ => '$v',
    };

String _bytes(List<int> bytes, {bool readable = false}) {
  if (readable) {
    try {
      final text = utf8.decode(bytes);
      if (!text.contains(RegExp(r'[\x00-\x08\x0e-\x1f]'))) return text;
    } on FormatException {
      // Shown as bytes.
    }
  }
  final hex = [
    for (final b in bytes.take(64)) b.toRadixString(16).padLeft(2, '0'),
  ].join();
  return '\\x$hex${bytes.length > 64 ? '… (${bytes.length} bytes)' : ''}';
}

String _connectProblem(DbConnection c, Object e) {
  if (e is pg.ServerException) {
    final m = e.message;
    if (m.contains('pg_hba.conf')) {
      final plain = RegExp('no encryption|SSL off').hasMatch(m) && !c.encrypt;
      return 'The server does not allow this PC, user, and database'
          '${plain ? ' without encryption' : ''}. '
          '${plain ? 'Turn on "Encrypt the connection". Or whoever' : 'Whoever'}'
          ' runs the server must add a line to its file pg_hba.conf. Its '
          'answer: $m';
    }
    return switch (e.code) {
      '28P01' => DbProblem.wrongUser,
      '28000' => '${DbProblem.wrongUser} Its answer: $m',
      '3D000' => DbProblem.noDatabase(c),
      _ => 'The server answered: ${asSentence(m)}',
    };
  }
  if (e is pg.BadCertificateException ||
      e is TlsException ||
      '$e'.contains('CERTIFICATE_VERIFY_FAILED')) {
    return '$e'.contains('CERTIFICATE') || e is pg.BadCertificateException
        ? DbProblem.certificate
        : 'An encrypted connection could not be set up. The encryption of the '
            'server may be too old. $e';
  }
  if (e is SocketException) {
    final code = e.osError?.errorCode;
    if (code == 10053 || code == 10054) return DbProblem.hungUp;
    if (e.message.contains('host lookup') || code == 11001 || code == 11004) {
      return DbProblem.notFound(c);
    }
    return DbProblem.noAnswer(c);
  }
  if (e is TimeoutException) {
    return '$e'.contains('SSL')
        ? '${c.place} answered, but did not finish setting up the encrypted '
            'connection. Try again. If it stays, look in the log of the server.'
        : DbProblem.noAnswer(c);
  }
  if (e is pg.PgException) {
    if (e.message.contains('does not support SSL')) {
      return DbProblem.noEncryption;
    }
    if (e.message.contains('SSL') || e.message.contains('closed')) {
      return 'Something at ${c.place} answered, but not like a PostgreSQL '
          'server. Check "Port".';
    }
    return 'The connection failed: ${e.message}';
  }
  return 'The connection failed.';
}

String _problem(DbRequest r, Object e, String? stopped) {
  // Only an error that the server sent tells that it took everything back.
  final answered = e is pg.ServerException && e.severity == pg.Severity.error;
  final alone = !r.read &&
      splitStatements(r.sql.single, SqlDialect.postgres).any(
          (s) => needsNoTransaction(s, SqlDialect.postgres));
  final after = r.read
      ? ''
      : answered && !alone
          ? ' Nothing was changed.'
          : ' $unknownOutcome';
  if (stopped == 'user') return 'Stopped by the user.$after';
  if (stopped == 'time' || e is pg.ServerException && e.code == '57014') {
    return 'Stopped: it ran longer than ${r.timeout.inSeconds} seconds.$after';
  }
  if (e is pg.ServerException) {
    final text = [
      asSentence(e.message),
      if (e.detail != null) asSentence(e.detail!),
      if (e.hint != null) asSentence(e.hint!),
      if (e.code == '25001') 'Run this statement alone, without others.',
    ].join(' ');
    return 'The server answered: $text$after';
  }
  return 'The connection to the server was lost.$after';
}
