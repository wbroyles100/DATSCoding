import 'dart:async';

import 'database.dart';
import 'db_tools.dart';
import 'sql_check.dart';

String _quote(String s) => "'${s.replaceAll("'", "''")}'";

/// The tables with their columns, or everything about one [table].
Future<String> describeDatabase(Databases databases, DbConnection c,
    String table, Future<void> cancel) async {
  final pg = c.dialect == SqlDialect.postgres;
  final plain = table.replaceAll(RegExp(r'["\[\]`]'), '');
  final dot = plain.indexOf('.');
  final schema = dot < 0 ? null : plain.substring(0, dot).trim();
  final name = plain.substring(dot + 1).trim();
  final one = table.isEmpty
      ? ''
      : pg
          ? 'AND lower(c.relname) = lower(${_quote(name)})'
              '${schema == null ? '' : ' AND lower(n.nspname) = lower(${_quote(schema)})'}'
          : 'AND lower(o.name) = lower(N${_quote(name)})'
              '${schema == null ? '' : ' AND lower(s.name) = lower(N${_quote(schema)})'}';
  final sql = pg ? _postgres(one) : _sqlServer(one);
  final r = await databases.run(
      c,
      DbRequest(table.isEmpty ? [sql.first] : sql,
          read: true, maxRows: 5000, cancel: cancel));

  final tables = <String, List<String>>{};
  for (final row in r.tables.first.rows) {
    tables.putIfAbsent('${row[0]}.${row[1]} (${row[2]})', () => []).add([
          row[3],
          row[4],
          if (row[5] == '1') 'NOT NULL',
          if (row[6] != null) 'default ${row[6]}',
        ].join(' '));
  }
  if (tables.isEmpty) {
    return table.isEmpty
        ? 'There are no tables that this user can see.'
        : 'There is no table "$table" that this user can see.';
  }
  final b = StringBuffer();
  if (table.isEmpty) {
    for (final MapEntry(:key, :value) in tables.entries) {
      b.writeln('$key: ${value.join(', ')}');
    }
    if (b.length > maxDatabaseText) {
      b
        ..clear()
        ..writeln('Too many tables to show their columns. Ask about one table '
            'for more.')
        ..writeAll([
          for (final MapEntry(:key, :value) in tables.entries)
            '$key, ${value.length} columns',
        ], '\n');
    }
    if (r.tables.first.more) b.writeln('\n(There are more tables.)');
    return b.toString().trim();
  }
  for (final MapEntry(:key, :value) in tables.entries) {
    b
      ..writeln(key)
      ..writeln('  ${value.join('\n  ')}');
  }
  for (final (i, title) in const ['Keys', 'Indexes'].indexed) {
    final rows = r.tables[i + 1].rows;
    if (rows.isEmpty) continue;
    b.writeln('$title:');
    for (final row in rows) {
      b.writeln('  ${row.whereType<String>().join(' ')}');
    }
  }
  return b.toString().trim();
}

List<String> _postgres(String one) {
  const from = 'FROM pg_catalog.pg_class c '
      'JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace ';
  final where = "WHERE c.relkind IN ('r', 'p', 'v', 'm', 'f') "
      "AND n.nspname NOT IN ('pg_catalog', 'information_schema') "
      "AND n.nspname NOT LIKE 'pg\\_%' $one ";
  return [
    "SELECT n.nspname, c.relname, CASE c.relkind WHEN 'v' THEN 'view' "
        "WHEN 'm' THEN 'materialized view' WHEN 'f' THEN 'foreign table' "
        "ELSE 'table' END, a.attname, "
        'pg_catalog.format_type(a.atttypid, a.atttypmod), '
        'CASE WHEN a.attnotnull THEN 1 ELSE 0 END, '
        'pg_catalog.pg_get_expr(d.adbin, d.adrelid) $from'
        'JOIN pg_catalog.pg_attribute a ON a.attrelid = c.oid '
        'AND a.attnum > 0 AND NOT a.attisdropped '
        'LEFT JOIN pg_catalog.pg_attrdef d ON d.adrelid = c.oid '
        'AND d.adnum = a.attnum ${where}ORDER BY 1, 2, a.attnum',
    'SELECT k.conname, pg_catalog.pg_get_constraintdef(k.oid) $from'
        'JOIN pg_catalog.pg_constraint k ON k.conrelid = c.oid '
        '${where}ORDER BY k.contype, k.conname',
    'SELECT pg_catalog.pg_get_indexdef(x.indexrelid) $from'
        'JOIN pg_catalog.pg_index x ON x.indrelid = c.oid '
        '${where}ORDER BY 1',
  ];
}

List<String> _sqlServer(String one) {
  const from = 'FROM sys.objects o JOIN sys.schemas s '
      'ON s.schema_id = o.schema_id ';
  final where = "WHERE o.type IN ('U', 'V') AND o.is_ms_shipped = 0 $one ";
  // One row per column, put together here for servers before 2017.
  String columns(String table, String column, String on, String order) =>
      "STUFF((SELECT ', ' + col.name FROM $table ic JOIN sys.columns col "
      'ON col.object_id = ic.$on AND col.column_id = ic.$column '
      "WHERE $order FOR XML PATH(''), TYPE).value('.', 'nvarchar(max)'), 1, 2, '')";
  return [
    "SELECT s.name, o.name, CASE o.type WHEN 'U' THEN 'table' ELSE 'view' END, "
        'c.name, t.name + CASE '
        "WHEN t.name IN ('varchar', 'char', 'varbinary', 'binary') THEN '(' + "
        "CASE c.max_length WHEN -1 THEN 'max' ELSE CAST(c.max_length AS varchar(9)) END + ')' "
        "WHEN t.name IN ('nvarchar', 'nchar') THEN '(' + "
        "CASE c.max_length WHEN -1 THEN 'max' ELSE CAST(c.max_length / 2 AS varchar(9)) END + ')' "
        "WHEN t.name IN ('decimal', 'numeric') THEN '(' + CAST(c.precision AS varchar(9)) "
        "+ ', ' + CAST(c.scale AS varchar(9)) + ')' ELSE '' END "
        "+ CASE c.is_identity WHEN 1 THEN ' identity' ELSE '' END, "
        '1 - CAST(c.is_nullable AS int), d.definition $from'
        'JOIN sys.columns c ON c.object_id = o.object_id '
        'JOIN sys.types t ON t.user_type_id = c.user_type_id '
        'LEFT JOIN sys.default_constraints d ON d.object_id = c.default_object_id '
        '${where}ORDER BY s.name, o.name, c.column_id',
    "SELECT f.name, 'FOREIGN KEY (' + "
        '${columns('sys.foreign_key_columns', 'parent_column_id', 'parent_object_id', 'ic.constraint_object_id = f.object_id ORDER BY ic.constraint_column_id')}'
        " + ') REFERENCES ' + OBJECT_SCHEMA_NAME(f.referenced_object_id) + '.' + "
        "OBJECT_NAME(f.referenced_object_id) + ' (' + "
        '${columns('sys.foreign_key_columns', 'referenced_column_id', 'referenced_object_id', 'ic.constraint_object_id = f.object_id ORDER BY ic.constraint_column_id')}'
        " + ')' $from"
        'JOIN sys.foreign_keys f ON f.parent_object_id = o.object_id $where'
        "UNION ALL SELECT k.name, 'CHECK ' + k.definition $from"
        'JOIN sys.check_constraints k ON k.parent_object_id = o.object_id $where',
    "SELECT i.name, CASE WHEN i.is_primary_key = 1 THEN 'PRIMARY KEY' "
        "WHEN i.is_unique = 1 THEN 'UNIQUE' ELSE 'INDEX' END + ' (' + "
        '${columns('sys.index_columns', 'column_id', 'object_id', 'ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.is_included_column = 0 ORDER BY ic.key_ordinal')}'
        " + ')' $from"
        'JOIN sys.indexes i ON i.object_id = o.object_id AND i.type > 0 $where',
  ];
}
