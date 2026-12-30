// Runs against a real SQL Server when DATS_CODING_TEST_SQLSERVER names a
// throwaway one that the Windows user may do anything on. See README.md.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:dats_coding/core/db/database.dart';
import 'package:dats_coding/core/db/describe.dart';
import 'package:dats_coding/core/db/sql_check.dart';
import 'package:dats_coding/core/db/sql_server.dart';

final _server = Platform.environment['DATS_CODING_TEST_SQLSERVER'];

DbConnection _at(String server, {String database = 'app_test', int? port}) =>
    DbConnection(
        name: 'Test',
        dialect: SqlDialect.sqlServer,
        server: server,
        port: port,
        database: database,
        windowsSignIn: true,
        // LocalDB has no encryption.
        encrypt: false);

Matcher _says(String text) => throwsA(isA<DbException>()
    .having((e) => e.message, 'message', contains(text)));

void main() {
  final helpers = SqlServerHelpers();
  tearDownAll(helpers.close);

  test('the address is made for TCP', () {
    expect(SqlServerHelpers.dataSource(_at('db1', port: 1433)), 'tcp:db1,1433');
    expect(SqlServerHelpers.dataSource(_at(r'db1\two')), r'tcp:db1\two');
    expect(SqlServerHelpers.dataSource(_at(r'(localdb)\x')), r'(localdb)\x');
  });

  test('a server that is not there', () async {
    const r = DbRequest(['SELECT 1'], read: true);
    final closed = await ServerSocket.bind('127.0.0.1', 0);
    final port = closed.port;
    await closed.close();
    await Future.wait([
      expectLater(helpers.run(_at('no-such-host.invalid', port: 1433), '', r),
          _says('no server named')),
      expectLater(helpers.run(_at('127.0.0.1', port: port), '', r),
          _says('does not answer on port $port')),
    ]);
  }, timeout: const Timeout(Duration(seconds: 90)));

  test('a server that says nothing', () async {
    final silent = await ServerSocket.bind('127.0.0.1', 0);
    silent.listen((_) {});
    final clock = Stopwatch()..start();
    await expectLater(
        helpers.run(_at('127.0.0.1', port: silent.port), '',
            const DbRequest(['SELECT 1'], read: true)),
        _says('does not answer'));
    expect(clock.elapsed.inSeconds, lessThan(20));
    await silent.close();
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('Stop ends the wait for a server that says nothing', () async {
    final silent = await ServerSocket.bind('127.0.0.1', 0);
    silent.listen((_) {});
    final cancel = Completer<void>();
    Timer(const Duration(seconds: 2), cancel.complete);
    final clock = Stopwatch()..start();
    await expectLater(
        helpers.run(_at('127.0.0.1', port: silent.port), '',
            DbRequest(['DELETE FROM t'], read: false, cancel: cancel.future)),
        _says('before anything was run'));
    expect(clock.elapsed.inSeconds, lessThan(12));
    await silent.close();
  }, timeout: const Timeout(Duration(seconds: 60)));

  group('real server', skip: _server == null ? 'none given' : false, () {
    final c = _at(_server ?? '');
    Future<DbResult> read(String sql, {int rows = 200, Duration? time, Future<void>? cancel}) =>
        helpers.run(c, '', DbRequest([sql], read: true, maxRows: rows,
            timeout: time ?? const Duration(seconds: 30), cancel: cancel));
    Future<DbResult> change(String sql, {Duration? time, Future<void>? cancel}) =>
        helpers.run(c, '', DbRequest([sql], read: false,
            timeout: time ?? const Duration(seconds: 30), cancel: cancel));
    Future<String?> one(String sql) async => (await read(sql)).tables.single.rows.single.single;

    setUpAll(() async {
      final master = _at(_server!, database: 'master');
      await helpers.run(master, '', const DbRequest(
          ["IF DB_ID('app_test') IS NOT NULL DROP DATABASE app_test"], read: false));
      await helpers.run(master, '',
          const DbRequest(['CREATE DATABASE app_test'], read: false));
      await change('CREATE TABLE t (id int PRIMARY KEY, name nvarchar(50))');
      await change("INSERT INTO t VALUES (1, N'one'), (2, N'zwei ü 中'), (3, NULL)");
    });

    tearDownAll(() => helpers.run(_at(_server!, database: 'master'), '',
        const DbRequest(['DROP DATABASE app_test'], read: false)));

    test('values come back as text', () async {
      final r = await read("SELECT id, name, CAST('2024-05-06' AS date) d, "
          "CAST('2024-05-06 07:08:09.5' AS datetime2) dt, CAST(1.50 AS decimal(38,2)) m, "
          "0x0aff b, CAST(1 AS bit) f, 1.5e0 r, geography::Point(1, 2, 4326) g, "
          "CAST('99999999999999999999999999999999999.5' AS decimal(38,1)) big "
          'FROM t ORDER BY id');
      final t = r.tables.single;
      expect(t.columns.take(3), ['id', 'name', 'd']);
      expect(t.rows[1].take(8), [
        '2', 'zwei ü 中', '2024-05-06', '2024-05-06 07:08:09.5', '1.50', //
        '0x0AFF', 'True', '1.5',
      ]);
      expect(t.rows[1].last, '99999999999999999999999999999999999.5');
      expect(t.rows[2][1], isNull);
    });

    test('a read cannot keep a change', () async {
      // The check would not let this through; the server must not either.
      await helpers.run(c, '', const DbRequest(['DELETE FROM t'], read: true));
      expect(await one('SELECT count(*) FROM t'), '3');
    });

    test('rows are limited, also of an endless query', () async {
      final r = await read('SELECT a.object_id FROM sys.all_columns a, sys.all_columns b, sys.all_columns c', rows: 7);
      expect(r.tables.single.rows, hasLength(7));
      expect(r.tables.single.more, isTrue);
    });

    test('changes are kept, and counted', () async {
      final r = await change("UPDATE t SET name = 'x' WHERE id < 3");
      expect(r.affected, 2);
      expect(await one('SELECT count(*) FROM t WHERE name = \'x\''), '2');
      final out = await change('INSERT INTO t OUTPUT inserted.id VALUES (10, NULL)');
      expect(out.tables.single.rows, [['10']]);
      await change('DELETE FROM t WHERE id = 10');
    });

    test('an error takes back the whole batch, also a late one', () async {
      await expectLater(change('DELETE FROM t; SELECT 1; SELECT 1/0'), _says('Nothing was changed.'));
      await expectLater(change('DELETE FROM t; SELECT * FROM nowhere'), _says('nowhere'));
      expect(await one('SELECT count(*) FROM t'), '3');
    });

    test('transactions in the SQL itself', () async {
      await expectLater(change('BEGIN TRAN; DELETE FROM t'), _says('did not commit'));
      expect(await one('SELECT count(*) FROM t'), '3');
      await change('BEGIN TRAN; INSERT INTO t VALUES (11, NULL); COMMIT');
      expect(await one('SELECT count(*) FROM t'), '4');
      final r = await change('DELETE FROM t WHERE id = 11; COMMIT');
      expect(r.note, contains('ended its transaction'));
      expect(await one('SELECT count(*) FROM t'), '3');
    });

    test('the time limit takes a change back', () async {
      await expectLater(change("DELETE FROM t; WAITFOR DELAY '0:0:20'", time: const Duration(seconds: 1)),
          _says('longer than 1 seconds. Nothing was changed.'));
      expect(await one('SELECT count(*) FROM t'), '3');
    });

    test('Stop ends a query at the server', () async {
      final cancel = Completer<void>();
      Timer(const Duration(seconds: 1), cancel.complete);
      final clock = Stopwatch()..start();
      await expectLater(change("DELETE FROM t; WAITFOR DELAY '0:0:20'", cancel: cancel.future),
          _says('Stopped by the user. Nothing was changed.'));
      expect(clock.elapsed.inSeconds, lessThan(8));
      expect(await one('SELECT count(*) FROM t'), '3');
    });

    test('losing the connection leaves the outcome open', () async {
      // Ends its own connection, as a network failure would.
      final lost = change("DECLARE @s nvarchar(99) = 'KILL ' + CAST(@@SPID AS varchar(9)); "
          'DELETE FROM t; WAITFOR DELAY \'0:0:5\'');
      Future<void> kill() async {
        for (var i = 0; i < 20; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          final spid = (await read("SELECT session_id FROM sys.dm_exec_requests WHERE wait_type = 'WAITFOR'")).tables.single.rows;
          if (spid.isEmpty) continue;
          await change('KILL ${spid.first.first}');
          return;
        }
      }
      unawaited(kill());
      await expectLater(lost, _says('not known whether'));
      expect(await one('SELECT count(*) FROM t'), '3');
    });

    test('tables are described', () async {
      await change('CREATE TABLE u (id int IDENTITY PRIMARY KEY, t_id int NOT NULL '
          'CONSTRAINT fk_t REFERENCES t (id), price decimal(9, 2) DEFAULT 0, '
          "code varchar(5) CONSTRAINT ck CHECK (code <> '&'), INDEX ix (code, t_id))");
      final dir = Directory.systemTemp.createTempSync('dats_ms');
      final dbs = Databases(File('${dir.path}/d.json'))..put(c);
      final never = Completer<void>().future;
      final all = await describeDatabase(dbs, dbs.all.single, '', never);
      expect(all, contains('dbo.t (table): id int NOT NULL, name nvarchar(50)'));
      final u = await describeDatabase(dbs, dbs.all.single, '[dbo].[U]', never);
      expect(u, contains('id int identity NOT NULL\n'));
      expect(u, contains('price decimal(9, 2) default ((0))'));
      expect(u, contains('fk_t FOREIGN KEY (t_id) REFERENCES dbo.t (id)'));
      expect(u, contains("CHECK ([code]<>'&')"));
      expect(u, contains('PRIMARY KEY (id)'));
      expect(u, contains('ix INDEX (code, t_id)'));
      expect(await describeDatabase(dbs, dbs.all.single, "x'y", never), contains('no table'));
      dbs.close();
      dir.deleteSync(recursive: true);
    });

    test('nothing that the check lets through writes', () async {
      // Each runs on the server as a read, and must not be refused as SQL.
      for (final sql in [
        'SELECT TOP (1) * FROM [dbo].[t] WITH (NOLOCK)',
        "SELECT STUFF((SELECT ',' + name FROM t FOR XML PATH('')), 1, 1, '')",
        'WITH a (x, y) AS (SELECT 1, 2), b(z) AS (SELECT 3) SELECT * FROM a, b',
        'SELECT DB_NAME(), @@VERSION, GETDATE(), ISNULL(NULL, 0)',
        '-- a\n/* b /* c */ d */ SELECT 1;',
      ]) {
        expect(isCertainRead(sql, SqlDialect.sqlServer), isTrue, reason: sql);
        await read(sql);
      }
    });

    test('long SQL arrives whole', () async {
      final text = 'ü中x' * 40000;
      expect(await one("SELECT len(N'$text')"), '120000');
    });

    test('two at the same time', () async {
      final clock = Stopwatch()..start();
      await Future.wait([
        change("WAITFOR DELAY '0:0:3'"),
        change("WAITFOR DELAY '0:0:3'"),
      ]);
      expect(clock.elapsed.inMilliseconds, lessThan(5900));
    });

    test('wrong database and user, and no encryption', () async {
      await expectLater(helpers.run(DbConnection(name: 'a', dialect: SqlDialect.sqlServer, server: _server!,
              database: 'master', windowsSignIn: true), '', const DbRequest(['SELECT 1'], read: true)),
          _says('does not offer encryption'));
      await expectLater(helpers.run(_at(_server!, database: 'nope'), '', const DbRequest(['SELECT 1'], read: true)),
          _says('no database "nope"'));
      await expectLater(
          helpers.run(DbConnection(name: 'a', dialect: SqlDialect.sqlServer, server: _server!,
              database: 'master', user: 'nobody', encrypt: false), 'hunter2!',
              const DbRequest(['SELECT 1'], read: true)),
          _says('user name or password'));
    });
  });
}
