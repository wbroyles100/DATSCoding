import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:dats_coding/core/db/database.dart';
import 'package:dats_coding/core/db/sql_check.dart';

import 'fake_postgres.dart';

const _secret = 'pa55-word!';

Matcher _says(String text) => throwsA(isA<DbException>()
    .having((e) => e.message, 'message', contains(text))
    .having((e) => e.message, 'message', isNot(contains(_secret))));

void main() {
  late Directory dir;
  late FakePostgres server;
  late Databases dbs;
  setUp(() async {
    dir = Directory.systemTemp.createTempSync('dats_db');
    server = await FakePostgres.start();
    dbs = Databases(File('${dir.path}/databases.json'));
  });
  tearDown(() async {
    dbs.close();
    await server.stop();
    dir.deleteSync(recursive: true);
  });

  DbConnection at({
    String name = 'Shop',
    String host = '127.0.0.1',
    int? port,
    bool encrypt = true,
    bool trust = true,
    bool claude = false,
  }) =>
      DbConnection(
          name: name,
          dialect: SqlDialect.postgres,
          server: host,
          port: port ?? server.port,
          database: 'shop',
          user: 'app',
          encrypt: encrypt,
          trustCertificate: trust,
          claude: claude);
  Future<DbResult> run(DbConnection c, String sql,
          {bool read = true, String password = _secret, Duration? time, Future<void>? cancel, int rows = 200}) =>
      dbs.run(c, DbRequest([sql], read: read, maxRows: rows,
              timeout: time ?? const Duration(seconds: 30), cancel: cancel),
          password: password);

  group('saved connections', () {
    test('the password is only saved encrypted, and comes back', () async {
      dbs.put(at(), password: _secret);
      final text = dbs.file.readAsStringSync();
      expect(text, isNot(contains(_secret)));
      expect(text, isNot(contains(base64.encode(utf8.encode(_secret)))));
      final again = Databases(dbs.file);
      expect(again.all.single.name, 'Shop');
      expect(again.hasPassword(again.all.single), isTrue);
      await again.run(again.all.single, const DbRequest(['SELECT 1'], read: true));
      again.close();
    });

    test('editing keeps the password unless there is a new one', () async {
      dbs.put(at(), password: _secret);
      dbs.put(at(name: 'New'), old: dbs.all.single);
      await dbs.run(dbs.all.single, const DbRequest(['SELECT 1'], read: true));
      dbs.put(at(), old: dbs.all.single, password: 'wrong');
      await expectLater(
          dbs.run(dbs.all.single, const DbRequest(['SELECT 1'], read: true)),
          _says('user name or password'));
      dbs.remove(dbs.all.single);
      expect(Databases(dbs.file).all, isEmpty);
    });

    test('names are different, and new ones are not for Claude', () {
      dbs.put(at(), password: 'x');
      expect(() => dbs.put(at(name: 'shop'), password: 'x'), _says('already'));
      expect(dbs.allowed(claude: false), hasLength(1));
      expect(dbs.allowed(claude: true), isEmpty);
    });

    test('a damaged file is not replaced', () {
      dbs.file.writeAsStringSync('{"connections": [{"password": "abc"');
      final d = Databases(dbs.file);
      expect(d.problem, isNot(contains('abc')));
      expect(() => d.put(at()), _says('cannot be read'));
      expect(dbs.file.readAsStringSync(), contains('abc'));
    });

    test('a password from another user or PC is asked for again', () async {
      dbs.put(at(), password: 'x');
      final j = jsonDecode(dbs.file.readAsStringSync()) as Map;
      j['connections'][0]['password'] = base64.encode(List.filled(200, 7));
      dbs.file.writeAsStringSync(jsonEncode(j));
      final d = Databases(dbs.file);
      await expectLater(
          d.run(d.all.single, const DbRequest(['SELECT 1'], read: true)),
          _says('Enter it again'));
    });
  });

  group('PostgreSQL connecting says what is wrong', () {
    test('certificate', () => expectLater(run(at(trust: false), 'SELECT 1'), _says('Trust server certificate')));
    test('no encryption at the server: never goes on without', () async {
      server.tls = false;
      await expectLater(run(at(), 'SELECT 1'), _says('Encrypt the connection'));
      expect(server.log, isEmpty);
    });
    test('without encryption when chosen', () async {
      server.tls = false;
      await run(at(encrypt: false), 'SELECT 1');
    });
    test('password', () => expectLater(run(at(), 'SELECT 1', password: 'nope!'), _says('"Password"')));
    test('database', () async {
      server.refuse = ('3D000', 'database "shop" does not exist');
      await expectLater(run(at(), 'SELECT 1'), _says('no database "shop"'));
    });
    test('pg_hba.conf', () async {
      server.refuse = ('28000', 'no pg_hba.conf entry for host "192.0.2.4", user "app", database "shop", no encryption');
      await expectLater(run(at(), 'SELECT 1'), _says('must add a line'));
      server.tls = false;
      await expectLater(run(at(encrypt: false), 'SELECT 1'), _says('Turn on "Encrypt'));
    });
    test('name', () => expectLater(run(at(host: 'no-such-host.invalid'), 'SELECT 1'), _says('no server named')));
    test('port', () async {
      final s = await ServerSocket.bind('127.0.0.1', 0);
      final port = s.port;
      await s.close();
      await expectLater(run(at(port: port), 'SELECT 1'), _says('does not answer on port $port'));
    });
    test('a server that says nothing', () async {
      final s = await ServerSocket.bind('127.0.0.1', 0);
      s.listen((_) {});
      final clock = Stopwatch()..start();
      await expectLater(run(at(port: s.port), 'SELECT 1'), _says('does not answer'));
      expect(clock.elapsed.inSeconds, lessThan(15));
      await s.close();
    });
    test('an error that repeats the password does not show it', () async {
      server.refuse = ('XX000', 'bad $_secret here');
      await expectLater(run(at(), 'SELECT 1'), _says('bad ••• here'));
    });
  });

  group('PostgreSQL queries', () {
    test('a read runs read-only, through a cursor, as one statement', () async {
      final r = await run(at(), 'SELECT * FROM t; -- all');
      expect(r.tables.single.rows, [['1', 'one'], ['2', null]]);
      final log = server.log.join('\n');
      expect(log, contains(RegExp('BEGIN.*READ ONLY')));
      expect(log, contains('extended: DECLARE app_0 NO SCROLL CURSOR FOR SELECT * FROM t'));
      expect(log, contains('statement_timeout'));
      await expectLater(run(at(), 'SELECT 1; DELETE FROM t'), _says('one single query'));
      expect(server.log.join(), isNot(contains('DELETE')));
      expect((await run(at(), 'SHOW server_version')).tables, hasLength(1));
      expect(server.log, contains('extended: SHOW server_version'));
    });

    test('rows are limited', () async {
      server.rows = [for (var i = 0; i < 9; i++) ['$i', 'x']];
      final r = await run(at(), 'SELECT 1', rows: 5);
      expect(r.tables.single.rows, hasLength(5));
      expect(r.tables.single.more, isTrue);
    });

    test('a change is one transaction', () async {
      final r = await run(at(), "DELETE FROM t; INSERT INTO u VALUES (';')", read: false);
      expect(r.affected, 3);
      expect(server.log.where((l) => !l.contains('SET') && !l.contains('pid')), [
        contains('BEGIN'), 'extended: DELETE FROM t',
        "extended:  INSERT INTO u VALUES (';')", contains('COMMIT'),
      ]);
    });

    test('an error in a change takes all of it back', () async {
      await expectLater(run(at(), 'DELETE FROM t; DELETE FROM boom', read: false),
          _says('"boom" does not exist. Nothing was changed.'));
      expect(server.log.last, contains('ROLLBACK'));
    });

    test('statements that refuse transactions run without one', () async {
      await run(at(), 'VACUUM t', read: false);
      expect(server.log.join(), isNot(contains('BEGIN')));
      await expectLater(run(at(), 'VACUUM boom', read: false), _says('not known'));
    });

    test('functions run for every row after approval', () async {
      final r = await run(at(), 'SELECT f(id) FROM t', read: false);
      expect(r.tables.single.rows, hasLength(2));
      expect(server.log, contains('simple: MOVE FORWARD ALL FROM app_0'));
    });

    test('a lost connection is reported, never repeated', () async {
      await expectLater(run(at(), 'DELETE FROM vanish', read: false), _says('not known whether'));
      expect(server.log.where((l) => l.contains('DELETE')), hasLength(1));
      await expectLater(run(at(), 'SELECT vanish'), _says('connection to the server was lost'));
      // The next one has a connection of its own.
      await run(at(), 'SELECT 1');
    });

    test('Stop and the time limit cancel at the server', () async {
      final cancel = Completer<void>();
      Timer(const Duration(milliseconds: 300), cancel.complete);
      await expectLater(run(at(), 'SELECT slow', cancel: cancel.future), _says('Stopped by the user.'));
      expect(server.log, contains('simple: SELECT pg_cancel_backend(77)'));
      await expectLater(run(at(), 'DELETE FROM slow', read: false, time: const Duration(seconds: 1)),
          _says('longer than 1 seconds. Nothing was changed.'));
    });
  });
}
