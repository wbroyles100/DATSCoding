import 'package:flutter_test/flutter_test.dart';
import 'package:dats_coding/core/db/sql_check.dart';

/// Every entry must run without asking.
const _readBoth = [
  'SELECT 1',
  'select * from orders;',
  ' \r\n\tSELECT a, b FROM t WHERE x = 1 ;  ; ',
  '-- what is in there\nSELECT * FROM t -- end',
  '/* a /* nested */ comment; drop table t */ SELECT 1',
  "SELECT 'delete from t; drop table t', 'it''s -- fine /*' FROM t",
  'SELECT "delete", "a""b;drop" FROM "drop table"',
  'WITH a AS (SELECT 1 AS n) SELECT * FROM a',
  'WITH a (x, y) AS (SELECT 1, 2), b(z) AS (SELECT 3) SELECT * FROM a, b',
  'SELECT count(*), sum(x), max(y) FROM t GROUP BY z HAVING count(*) > 1',
  'SELECT row_number() OVER (PARTITION BY a ORDER BY b) FROM t',
  'SELECT CASE WHEN (a > 1) THEN (2) ELSE (3) END FROM t',
  'SELECT CAST(x AS varchar(10)), CAST(y AS decimal(10, 2)) FROM t',
  'SELECT * FROM t WHERE x IN (1, 2) AND EXISTS (SELECT 1 FROM u)',
  'SELECT * FROM (SELECT 1 AS a) AS s(a) UNION ALL SELECT 2',
  'SELECT created, updated_at, deleted, is_set, dropdown, inserted FROM t',
  'SELECT t.a, u.b FROM s.t JOIN s.u ON (t.id = u.id)',
  'SELECT a FROM t GROUP BY GROUPING SETS ((a), ())',
  'SELECT a FROM t GROUP BY ROLLUP (a) ORDER BY (a)',
  'SELECT -1.5e10, .5, 1., 0 FROM t ORDER BY 1 OFFSET 5 ROWS',
  "SELECT 'ü 中 \u202e' AS \"größe\"",
];
const _readPostgres = [
  'VALUES (1), (2)',
  'TABLE orders',
  'SHOW server_version',
  'EXPLAIN SELECT * FROM t',
  'EXPLAIN (VERBOSE, COSTS off) SELECT * FROM t',
  r"SELECT E'it\'s; drop table t', $$ delete ' from $$, $x$ $$ ; $x$",
  r"SELECT x ~ '\d+$', data->>'a', data @> '{}'::jsonb, a::numeric(10,2) FROM t",
  'WITH RECURSIVE t(n) AS (VALUES (1) UNION ALL SELECT n+1 FROM t WHERE n < 9) '
      'SELECT sum(n) FROM t',
  'WITH a(x) AS NOT MATERIALIZED (SELECT 1) SELECT * FROM a',
  "SELECT date_trunc('day', now()), open, close, comment FROM prices LIMIT 5",
  "SELECT arr[1], ARRAY(SELECT 1), string_agg(a, ',' ORDER BY b) "
      'FILTER (WHERE a > 1) FROM t',
  "SELECT E'a', 'b'",
];
const _readSqlServer = [
  'SELECT TOP (10) * FROM [dbo].[Order Details] WITH (NOLOCK)',
  'SELECT [a]]b;drop], [delete] FROM [drop]',
  'SELECT DB_NAME(), @@VERSION, GETDATE(), ISNULL(a, 0) FROM Sales.dbo.t',
  "SELECT STUFF((SELECT ',' + x FROM t FOR XML PATH('')), 1, 1, '')",
  'SELECT a FROM t ORDER BY a OFFSET (5) ROWS FETCH NEXT (5) ROWS ONLY',
  "SELECT N'x', CONVERT(varchar(10), GETDATE(), 120) FROM t OPTION (RECOMPILE)",
  "SELECT * FROM OPENJSON(N'[1]') WITH (a int)",
  'SELECT * FROM t CROSS APPLY (SELECT 1 AS b) x',
];

/// Every entry must be asked about.
const _askBoth = [
  '', '   ', ';', '-- only a comment', '/* open', "SELECT 'open", 'SELECT "open',
  'DELETE FROM t', 'UPDATE t SET a = 1', 'INSERT INTO t VALUES (1)',
  'MERGE INTO t USING u ON 1=1 WHEN MATCHED THEN DELETE',
  'DROP TABLE t', 'TRUNCATE TABLE t', 'CREATE TABLE t (a int)', 'ALTER TABLE t ADD a int',
  'GRANT SELECT ON t TO x', 'REVOKE SELECT ON t FROM x', 'EXEC foo', 'CALL foo()',
  'SELECT 1; DELETE FROM t', 'SELECT 1; SELECT 2', 'SELECT 1;;x',
  'SELECT * INTO x FROM t', 'SELECT 1/**/INTO/**/x FROM t',
  'WITH a AS (DELETE FROM t RETURNING *) SELECT * FROM a',
  'WITH a AS (SELECT 1) DELETE FROM t',
  'WITH a AS (SELECT 1) INSERT INTO t SELECT * FROM a',
  'SELECT * FROM t FOR UPDATE',
  'SELECT /* /* */ 1; */ 2; DROP TABLE t; -- */',
  "SELECT 'a'' '; DROP TABLE t; --'",
  "SELECT 'a'; DROP TABLE t --'",
  '--\nDELETE FROM t', '/**/DELETE FROM t',
  '-- x\r DELETE FROM t', '-- SELECT\u2028DELETE FROM t', '-- \u0085 x\nSELECT 1',
  'SELECT 1 -- x\rDELETE FROM t',
  'SELECT by(1)', 'SELECT over(1)', 'SELECT 1, rollup(2)', 'SELECT sets(1)',
  'SELECT my_function(1)', 'SELECT dbo.fn(1)', 'SELECT public.f(1) FROM t',
  'SELECT "f"(1)', 'SELECT f (1)', 'SELECT f/**/(1)', 'SELECT f --\n (1)',
  'SELECT * FROM myfn(1) x', 'SELECT * FROM a, myfn(1) AS (x int)',
  'SELECT * FROM a, myfn(x) AS (selected int)',
  'WITH a AS (SELECT 1) SELECT * FROM a, myfn(x) AS (with_x int)',
  'SELECT 1INTO x', 'SELECT 1eexec foo', 'SELECT 0xFFexec foo', 'SELECT 1.eexec foo',
  'ＤＥＬＥＴＥ FROM t', 'SELECT 1 ＩＮＴＯ x', 'SELECT\u00a01', 'SELECT\u00001', 'SELECT 1 \u200b',
  'SELECT {fn now()}', '{call foo}', r'SELECT 1 \g', 'SELECT `a`',
  '(SELECT 1)', 'BEGIN; SELECT 1; COMMIT', 'BEGIN TRAN SELECT 1',
  'SET x = 1', 'USE master', 'DECLARE x CURSOR FOR SELECT 1', 'LOCK TABLE t',
  'EXPLAIN DELETE FROM t', 'EXPLAIN ANALYZE SELECT 1', 'x', 'SELEC 1',
];
const _askPostgres = [
  'EXPLAIN (ANALYZE) SELECT 1', 'EXPLAIN (VERBOSE, ANALYSE true) SELECT 1',
  'EXPLAIN EXECUTE p', "COPY t TO PROGRAM 'x'", "COPY t FROM '/etc/passwd'",
  "DO \$\$ BEGIN DELETE FROM t; END \$\$",
  "SELECT pg_read_file('/etc/passwd')", 'SELECT pg_catalog.pg_read_file(x)',
  "SELECT ('/etc/passwd'::text).pg_read_file", "SELECT ('x'::text).\"pg_ls_dir\"",
  "SELECT (a[1]).f FROM t", 'SELECT (t).danger FROM t',
  "SELECT * FROM dblink('host=x', 'delete from t') AS x(a int)",
  "SELECT lo_import('/etc/passwd')", "SELECT lo_export(1, '/x')",
  'SELECT pg_terminate_backend(1)', "SELECT setval('s', 1)", "SELECT nextval('s')",
  "SELECT set_config('a', 'b', false)", 'SELECT pg_sleep(100)',
  "SELECT pg_notify('a', 'b')", 'SELECT pg_advisory_lock(1)',
  "SELECT query_to_xml('delete from t', true, true, '')",
  r"SELECT E'\'; DELETE FROM t; --'; DELETE FROM t",
  "SELECT 'a\\'; DELETE FROM t; --'",
  "SELECT E'a'\n'\\'; DELETE FROM t; --'",
  "SELECT E'a' -- x\n '\\' || foo() || '",
  "SELECT eE'\\' || foo() || '\\'",
  r'SELECT U&"d\0061nger"(1)', r"SELECT U&'\0027'", r'SELECT $1',
  r"SELECT $a$ $b$ $a$; DELETE FROM t; $b$ $b$", r'SELECT $a$ open',
  r'SELECT a$$; DELETE FROM t; $$',
  "SELECT 'x'::mytype(1)", 'SELECT 1 OPERATOR(public.+)(2)',
  'SELECT filter(1)', 'SELECT materialized(1)', 'SELECT explain(1)',
  'SELECT array[1].f', 'VACUUM', 'LISTEN x', 'RESET ALL', 'CHECKPOINT',
  "PREPARE p AS SELECT 1", 'REFRESH MATERIALIZED VIEW v',
];
const _askSqlServer = [
  'SELECT 1 DELETE FROM t', 'SELECT 1 EXEC xp_cmdshell x', "SELECT 1 EXECUTE('x')",
  'SELECT 1 DROP TABLE t', 'SELECT 1 TRUNCATE TABLE t', "SELECT 1 WAITFOR DELAY '1'",
  'SELECT 1 SHUTDOWN', 'SELECT 1 KILL 5', 'SELECT 1 DBCC FREEPROCCACHE',
  "SELECT 1 BACKUP DATABASE a TO DISK = 'x'", 'SELECT 1 RECONFIGURE',
  'SELECT 1 SET NOCOUNT ON', 'SELECT 1 DECLARE @a int', 'SELECT 1 USE master',
  'SELECT 1 COMMIT', 'SELECT 1 SAVE TRAN a', 'SELECT 1 REVERT',
  'SELECT 1 RECEIVE * FROM q', 'SELECT 1 SEND ON CONVERSATION @x',
  'SELECT 1 WHILE 1=1 SELECT 2', "SELECT 1 IF 1=1 PRINT 'x'", 'SELECT 1 GOTO x',
  'SELECT 1 DISABLE TRIGGER a ON b', 'SELECT 1 UPDATE STATISTICS t',
  'SELECT 1 OPEN SYMMETRIC KEY k', 'SELECT 1 WRITETEXT a.b @p 1',
  "SELECT * FROM OPENROWSET('x', 'y', 'z')", "SELECT * FROM OPENQUERY(s, 'x')",
  "SELECT * FROM OPENDATASOURCE('a', 'b').c.d.e", 'SELECT * FROM srv.db.dbo.t',
  'SELECT * FROM srv.db..t', 'SELECT * FROM [srv].[db].[dbo].[t]',
  'SELECT * FROM srv...t', 'SELECT NEXT VALUE FOR dbo.s', 'SELECT dbo.f(1)',
  'SELECT [f](1)', 'SELECT * FROM sys.fn_get_audit_file(1, 2, 3)',
  'SELECT * FROM ::fn_x(1)', "SELECT * FROM t WITH (TABLOCKX)",
  'SHOW x', 'VALUES (1)', 'TABLE t', 'EXPLAIN SELECT 1',
  "SELECT 'a\\' EXEC foo --'", "SELECT E'\\' EXEC foo --'",
  'SELECT [a]] FROM t', 'SELECT [a] EXEC foo --]', r'SELECT $1',
  r"SELECT $$ ' $$ EXEC foo --'", "SELECT 1\nGO\nDROP TABLE t",
  'SELECT x.modify(1) FROM t', 'SELECT NEWSEQUENTIALID()',
];

void main() {
  for (final d in SqlDialect.values) {
    final pg = d == SqlDialect.postgres;
    test('${d.name}: reads run without asking', () {
      for (final s in [..._readBoth, ...pg ? _readPostgres : _readSqlServer]) {
        expect(isCertainRead(s, d), isTrue, reason: s);
      }
    });
    test('${d.name}: everything else asks', () {
      for (final s in [..._askBoth, ...pg ? _askPostgres : _askSqlServer]) {
        // Without the escapes of the other dialect this one is a plain string.
        if (pg && s.startsWith("SELECT 'a\\\\'")) continue;
        expect(isCertainRead(s, d), isFalse, reason: s);
      }
    });
    test('${d.name}: no word that writes gets through in any place', () {
      const reads = [
        'SELECT a FROM t WHERE b = 1 ORDER BY c',
        'WITH x AS (SELECT 1 AS n) SELECT n , 2 FROM x',
      ];
      for (final w in [
        'insert', 'Update', 'DELETE', 'merge', 'into', 'exec', 'EXECUTE', 'call',
        'do', 'create', 'alter', 'drop', 'truncate', 'grant', 'revoke', 'deny',
        'copy', 'set', 'use', 'declare', 'begin', 'commit', 'rollback', 'backup',
        'restore', 'bulk', 'openrowset', 'openquery', 'opendatasource', 'dbcc',
        'kill', 'waitfor', 'shutdown', 'reconfigure', 'lock', ';x', 'f(', 'xp_a',
      ]) {
        for (final r in reads) {
          final words = r.split(' ');
          for (var i = 0; i <= words.length; i++) {
            final s = ([...words]..insert(i, w)).join(' ');
            expect(isCertainRead(s, d), isFalse, reason: s);
          }
        }
      }
    });
  }

  test('one statement is told from several', () {
    const pg = SqlDialect.postgres;
    expect(singleStatement('SELECT 1 ; -- x', pg), 'SELECT 1 ');
    expect(singleStatement("SELECT ';'", pg), "SELECT ';'");
    expect(singleStatement('SELECT 1; SELECT 2', pg), isNull);
    expect(singleStatement(' ', pg), isNull);
  });

  test('statements that cannot be in a transaction', () {
    const pg = SqlDialect.postgres, ms = SqlDialect.sqlServer;
    for (final s in ['create database x', '/* a */ BACKUP DATABASE x', 'ALTER DATABASE x SET y']) {
      expect(needsNoTransaction(s, ms), isTrue, reason: s);
    }
    for (final s in ['VACUUM t', 'create index concurrently a on b (c)', 'DROP DATABASE x', 'call p()']) {
      expect(needsNoTransaction(s, pg), isTrue, reason: s);
    }
    for (final s in ['create table x (a int)', 'delete from t', "'"]) {
      expect(needsNoTransaction(s, ms), isFalse, reason: s);
      expect(needsNoTransaction(s, pg), isFalse, reason: s);
    }
  });

  test('SQL that the app cannot run is said before asking', () {
    const pg = SqlDialect.postgres, ms = SqlDialect.sqlServer;
    expect(cannotRun('BEGIN; DELETE FROM t; COMMIT', pg), contains('BEGIN'));
    expect(cannotRun('COPY t FROM STDIN', pg), contains('COPY'));
    expect(cannotRun('DROP TABLE t\n GO \nDROP TABLE u', ms), contains('GO'));
    expect(cannotRun(' -- x', pg), isNotNull);
    expect(cannotRun("DO \$\$ BEGIN COMMIT; END \$\$", pg), isNull);
    expect(cannotRun('BEGIN TRAN DELETE FROM t COMMIT', ms), isNull);
  });

  test('statements are split only where they end', () {
    const pg = SqlDialect.postgres;
    expect(splitStatements("a ';' ; b \$\$;\$\$; -- c;\n", pg),
        ["a ';' ", " b \$\$;\$\$"]);
    expect(splitStatements("a; '", pg), ["a; '"]);
    expect(isPlainSelect('SELECT f(1)', pg), isTrue);
    expect(isPlainSelect('WITH a AS (DELETE FROM t RETURNING 1) SELECT 1', pg), isFalse);
  });
}
