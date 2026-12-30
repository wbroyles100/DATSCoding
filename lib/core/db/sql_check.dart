/// The two kinds of SQL that the app knows.
enum SqlDialect { postgres, sqlServer }

enum _Kind { word, name, string, number, symbol }

class _Token {
  const _Token(this.kind, this.text, this.start, {this.escapes = false});
  final _Kind kind;

  /// Lower case for words and names; empty for strings.
  final String text;
  final int start;

  /// A PostgreSQL string with backslash escapes.
  final bool escapes;
  bool isWord(String w) => kind == _Kind.word && text == w;
  bool isSymbol(String s) => kind == _Kind.symbol && text == s;
}

class _Unclear implements Exception {}

/// Whether [sql] is one statement that certainly only reads. When in doubt the
/// answer is no, and the user is asked. This cannot look into the database: a
/// view or an operator there can call anything, so reads also run in a
/// transaction that cannot keep changes.
bool isCertainRead(String sql, SqlDialect dialect) {
  try {
    return _onlyReads(_tokens(sql, dialect), dialect);
  } on _Unclear {
    return false;
  }
}

/// [sql] without a semicolon at its end, or null if there is more than one
/// statement or it cannot be told.
String? singleStatement(String sql, SqlDialect dialect) {
  try {
    final tokens = _tokens(sql, dialect);
    final end = tokens.indexWhere((t) => t.isSymbol(';'));
    if (end < 0) return tokens.isEmpty ? null : sql;
    if (end == 0 || tokens.skip(end).any((t) => !t.isSymbol(';'))) return null;
    return sql.substring(0, tokens[end].start);
  } on _Unclear {
    return null;
  }
}

/// The statements in [sql], which must be run one by one. All of it when it
/// cannot be told where they end.
List<String> splitStatements(String sql, SqlDialect dialect) {
  try {
    final out = <String>[];
    var from = 0;
    var any = false;
    for (final t in _tokens(sql, dialect)) {
      if (!t.isSymbol(';')) {
        any = true;
        continue;
      }
      if (any) out.add(sql.substring(from, t.start));
      from = t.start + 1;
      any = false;
    }
    if (any) out.add(sql.substring(from));
    return out.isEmpty ? [sql] : out;
  } on _Unclear {
    return [sql];
  }
}

/// Lower-case words outside strings, comments, and quoted names, in order.
List<String> _words(String sql, SqlDialect dialect) {
  try {
    return [
      for (final t in _tokens(sql, dialect))
        if (t.kind == _Kind.word) t.text,
    ];
  } on _Unclear {
    return RegExp(r'\w+').allMatches(sql.toLowerCase()).map((m) => m[0]!).toList();
  }
}

bool hasWord(String sql, SqlDialect dialect, Set<String> any) =>
    _words(sql, dialect).any(any.contains);

/// Whether it is a query that gives rows and does not itself write, though a
/// function in it may.
bool isPlainSelect(String sql, SqlDialect dialect) {
  final w = _words(sql, dialect);
  return w.isNotEmpty &&
      const {'select', 'with', 'values', 'table'}.contains(w.first) &&
      !w.any(const {'insert', 'update', 'delete', 'merge', 'into'}.contains);
}

/// Whether the server refuses to run [sql] in a transaction, or it ends
/// transactions by itself.
bool needsNoTransaction(String sql, SqlDialect dialect) {
  final words = _words(sql, dialect);
  if (dialect == SqlDialect.sqlServer) {
    // One batch can hold several, without anything between them.
    return words.firstOrNull == 'kill' ||
        words.contains('reconfigure') ||
        words.indexed.any((w) => switch ((w.$2, words.elementAtOrNull(w.$1 + 1))) {
              ('create' || 'alter' || 'drop', 'database' || 'fulltext') => true,
              ('backup' || 'restore', 'database' || 'log') => true,
              _ => false,
            });
  }
  return switch (words) {
    ['vacuum' || 'call' || 'do', ...] => true,
    ['alter', 'system', ...] => true,
    ['reindex', 'database' || 'system' || 'schema', ...] => true,
    ['create' || 'alter' || 'drop', 'tablespace' || 'subscription', ...] => true,
    ['create' || 'drop', 'database', ...] => true,
    _ => words.contains('concurrently'),
  };
}

/// Why the app cannot run [sql] at all, before anyone is asked about it.
String? cannotRun(String sql, SqlDialect dialect) {
  final statements = splitStatements(sql, dialect);
  if (_words(sql, dialect).isEmpty) return 'There is no SQL in this.';
  if (dialect == SqlDialect.sqlServer) {
    return RegExp(r'^\s*go\s*;?\s*$', caseSensitive: false, multiLine: true)
            .hasMatch(sql)
        ? 'GO is not SQL. Leave it out, and run each part with its own call.'
        : null;
  }
  for (final s in statements) {
    final w = _words(s, dialect);
    if (const {
      'begin', 'start', 'commit', 'end', 'rollback', 'abort', 'savepoint',
      'release', //
    }.contains(w.firstOrNull)) {
      return 'Leave out BEGIN, COMMIT, and the like: everything in one call '
          'runs in one transaction already.';
    }
    if (w.firstOrNull == 'copy' &&
        (w.contains('stdin') || w.contains('stdout'))) {
      return 'COPY from or to this app is not possible. Use INSERT or SELECT.';
    }
  }
  return null;
}

final _start = RegExp('[A-Za-z_]');
final _part = RegExp(r'[A-Za-z0-9_$]');
final _tsqlStart = RegExp('[A-Za-z_@#]');
final _tsqlPart = RegExp(r'[A-Za-z0-9_$@#]');
final _number = RegExp(r'(0[xX][0-9a-fA-F]*|(\d+(\.\d*)?|\.\d+)([eE][+-]?\d+)?)');
final _dollar = RegExp(r'\$([A-Za-z_][A-Za-z0-9_]*)?\$');
const _symbols = '+-*/%<>=!~^&|,.():;?@#';

/// Splits SQL the way the server does. Throws [_Unclear] for anything that a
/// server could read in another way.
List<_Token> _tokens(String s, SqlDialect dialect) {
  final pg = dialect == SqlDialect.postgres;
  final out = <_Token>[];
  var i = 0;
  String at(int n) => n < s.length ? s[n] : '';

  /// The end of a quoted part that begins at [from], after its closing quote.
  int quoted(int from, String close, {bool escapes = false}) {
    for (var n = from + 1; n < s.length; n++) {
      if (escapes && s[n] == r'\') {
        n++;
      } else if (s[n] == close) {
        if (at(n + 1) != close) return n + 1;
        n++;
      }
    }
    throw _Unclear();
  }

  while (i < s.length) {
    final c = s[i];
    final start = i;
    if (' \t\r\n'.contains(c)) {
      i++;
    } else if (c == '-' && at(i + 1) == '-') {
      while (i < s.length && s[i] != '\n') {
        // Servers differ on whether these end a line.
        if ('\u0085\u2028\u2029\v\f'.contains(s[i]) ||
            s[i] == '\r' && at(i + 1) != '\n') {
          throw _Unclear();
        }
        i++;
      }
    } else if (c == '/' && at(i + 1) == '*') {
      var depth = 1;
      i += 2;
      while (depth > 0) {
        if (i >= s.length) throw _Unclear();
        if (s.startsWith('/*', i)) {
          depth++;
          i += 2;
        } else if (s.startsWith('*/', i)) {
          depth--;
          i += 2;
        } else {
          i++;
        }
      }
    } else if (c == "'") {
      var escapes = false;
      if (pg && out.isNotEmpty) {
        final before = out.last;
        // A string goes on in the next one, and keeps its escapes.
        if (before.escapes) throw _Unclear();
        if (before.isWord('e') && before.start == i - 1) {
          escapes = true;
          out.removeLast();
        }
      }
      i = quoted(i, "'", escapes: escapes);
      out.add(_Token(_Kind.string, '', start, escapes: escapes));
    } else if (c == '"' || c == '[' && !pg) {
      i = quoted(i, c == '"' ? '"' : ']');
      out.add(_Token(_Kind.name, s.substring(start + 1, i - 1).toLowerCase(), start));
    } else if (c == r'$' && pg) {
      final tag = _dollar.matchAsPrefix(s, i)?[0];
      if (tag == null) throw _Unclear();
      final end = s.indexOf(tag, i + tag.length);
      if (end < 0) throw _Unclear();
      i = end + tag.length;
      out.add(_Token(_Kind.string, '', start));
    } else if ((pg ? _start : _tsqlStart).hasMatch(c)) {
      final part = pg ? _part : _tsqlPart;
      while (i < s.length && part.hasMatch(s[i])) {
        i++;
      }
      final word = s.substring(start, i).toLowerCase();
      // U&"\0061" is a name in disguise.
      if (pg && word == 'u' && at(i) == '&' && '"\''.contains(at(i + 1))) {
        throw _Unclear();
      }
      out.add(_Token(_Kind.word, word, start));
    } else if (_number.matchAsPrefix(s, i) case final m?) {
      i = m.end;
      // SQL Server reads "1exec" as "1e" and "xec", others as "1" and "exec".
      if (i < s.length && (_tsqlPart.hasMatch(s[i]) || s.codeUnitAt(i) > 127)) {
        throw _Unclear();
      }
      out.add(_Token(_Kind.number, m[0]!, start));
    } else if (_symbols.contains(c) || pg && '[]'.contains(c)) {
      i++;
      out.add(_Token(_Kind.symbol, c, start));
    } else {
      // Other letters, invisible characters, braces, backslashes.
      throw _Unclear();
    }
  }
  return out;
}

Set<String> _set(String words) => words.trim().split(RegExp(r'\s+')).toSet();

/// Words that write, run something, or change the session, wherever they are.
/// T-SQL needs no semicolon between statements, so its list is longer.
final _never = _set('''
  insert update delete merge into exec execute call do create alter
  drop truncate grant revoke deny copy set use declare begin commit rollback
  backup restore bulk openrowset openquery opendatasource openxml dbcc kill
  waitfor shutdown reconfigure lock''');
final _neverPostgres = _set('analyze analyse');
final _neverSqlServer = _set('''
  print raiserror throw while goto return if break continue open close
  deallocate trigger conversation receive send revert setuser signature
  sensitivity writetext updatetext readtext save tran transaction checkpoint
  load rename tablockx tablock xlock updlock holdlock''');

/// Functions that reach files, other servers, or other sessions, or that write.
/// Calls are checked against [_functions]; this catches other ways to use them.
final _dangerous = RegExp('^("?)(pg_read_|pg_ls_|pg_stat_file|pg_file_|dblink|'
    r'lo_(import|export|unlink|create|put|from_bytea|open|truncate)|'
    'pg_terminate_|pg_cancel_|pg_reload_|pg_rotate_|pg_switch_|pg_create_|'
    'pg_drop_|pg_logical_|pg_replication_|pg_advisory_|pg_try_advisory_|'
    'pg_notify|pg_sleep|pg_promote|pg_export_|setval|nextval|set_config|'
    'query_to_xml|cursor_to_xml|table_to_xml|schema_to_xml|database_to_xml|'
    'xp_|sp_|fn_get_audit_file|fn_trace_|fn_xe_)');

/// Words that can stand before a parenthesis without being a function.
final _keywords = _set('''
  in values as exists any all some and or not on where from join select
  when then else case union intersect except having using distinct limit offset
  like ilike between is with group''');

/// Words that a function can have as its name, and what must stand before them
/// when they are none.
const _inPlace = {
  'by': {'order', 'group', 'partition'},
  'over': {')'},
  'filter': {')'},
  'sets': {'grouping'},
  'cube': {'by'},
  'rollup': {'by'},
  'materialized': {'as', 'not'},
};
final _keywordsPostgres = _set('array lateral');
final _keywordsSqlServer =
    _set('apply top option pivot unpivot path root raw next index tablesample');

const _types = '''
  numeric decimal dec varchar char character nchar float time interval bit''';

/// Built-in functions that only work something out or look something up.
const _both = '''
  count sum avg min max string_agg grouping row_number rank dense_rank
  percent_rank cume_dist ntile lag lead first_value last_value percentile_cont
  percentile_disc coalesce nullif greatest least cast abs ceiling floor round
  power sqrt exp log log10 sign pi degrees radians sin cos tan asin acos atan cot
  lower upper trim ltrim rtrim substring left right replace translate reverse
  concat concat_ws format ascii generate_series''';

final _functions = {
  SqlDialect.postgres: _set('''$_types $_both
    array_agg json_agg jsonb_agg json_object_agg jsonb_object_agg bool_and
    bool_or every bit_and bit_or bit_xor corr covar_pop covar_samp regr_avgx
    regr_avgy regr_count regr_intercept regr_r2 regr_slope stddev stddev_pop
    stddev_samp variance var_pop var_samp mode any_value nth_value row
    ceil trunc mod cbrt ln random width_bucket div gcd lcm factorial scale
    min_scale trim_scale atan2 sinh cosh tanh
    length char_length character_length octet_length bit_length initcap btrim
    substr lpad rpad position strpos overlay repeat split_part quote_ident
    quote_literal quote_nullable regexp_replace regexp_match regexp_matches
    regexp_split_to_array regexp_split_to_table regexp_count regexp_instr
    regexp_like regexp_substr starts_with chr md5 sha224 sha256 sha384 sha512
    encode decode to_hex string_to_array string_to_table array_to_string
    normalize convert_from convert_to
    now age date_part date_trunc date_bin extract make_date make_interval
    make_time make_timestamp make_timestamptz to_char to_date to_timestamp
    to_number clock_timestamp statement_timestamp transaction_timestamp
    timeofday isfinite justify_days justify_hours justify_interval
    current_timestamp current_time localtime localtimestamp
    to_json to_jsonb json_build_object jsonb_build_object json_build_array
    jsonb_build_array row_to_json array_to_json json_extract_path
    json_extract_path_text jsonb_extract_path jsonb_extract_path_text
    json_array_length jsonb_array_length json_each jsonb_each json_each_text
    jsonb_each_text json_object_keys jsonb_object_keys json_array_elements
    jsonb_array_elements json_array_elements_text jsonb_array_elements_text
    json_typeof jsonb_typeof jsonb_pretty jsonb_set jsonb_insert
    json_strip_nulls jsonb_strip_nulls jsonb_path_query jsonb_path_query_array
    jsonb_path_query_first jsonb_path_exists jsonb_path_match json_to_record
    json_to_recordset jsonb_to_record jsonb_to_recordset json_object
    jsonb_object
    array_length array_upper array_lower array_dims array_ndims cardinality
    unnest array_position array_positions array_append array_prepend array_cat
    array_remove array_replace generate_subscripts isempty lower_inc upper_inc
    lower_inf upper_inf
    to_tsvector to_tsquery plainto_tsquery phraseto_tsquery
    websearch_to_tsquery ts_rank ts_rank_cd ts_headline setweight
    host masklen network family broadcast netmask gen_random_uuid
    version current_database current_schema current_schemas current_setting
    pg_get_constraintdef pg_get_indexdef pg_get_viewdef pg_get_functiondef
    pg_get_expr pg_get_userbyid pg_typeof format_type obj_description
    col_description shobj_description pg_table_size pg_relation_size
    pg_total_relation_size pg_indexes_size pg_database_size pg_size_pretty
    pg_table_is_visible to_regclass to_regtype has_table_privilege
    has_schema_privilege has_column_privilege has_database_privilege
    pg_encoding_to_char pg_is_in_recovery pg_postmaster_start_time
    pg_backend_pid
    bpchar timestamp timestamptz timetz varbit varying'''),
  SqlDialect.sqlServer: _set('''$_types $_both
    count_big stdev stdevp var varp checksum_agg approx_count_distinct
    grouping_id atn2 square rand
    len datalength charindex patindex replicate space stuff quotename str
    string_split string_escape unicode soundex difference
    isnull iif choose convert try_cast try_convert parse try_parse isnumeric
    dateadd datediff datediff_big datename datepart datefromparts
    datetimefromparts datetime2fromparts datetimeoffsetfromparts timefromparts
    smalldatetimefromparts day month year eomonth getdate getutcdate
    sysdatetime sysutcdatetime sysdatetimeoffset switchoffset
    todatetimeoffset isdate date_bucket datetrunc
    newid checksum binary_checksum hashbytes
    json_value json_query isjson json_modify openjson json_object json_array
    json_path_exists
    object_id object_name object_schema_name object_definition schema_name
    schema_id db_name db_id col_name col_length columnproperty objectproperty
    objectpropertyex databasepropertyex serverproperty type_name type_id
    typeproperty indexproperty index_col user_name suser_sname suser_name
    original_login app_name host_name connectionproperty has_perms_by_name
    ident_current ident_seed ident_incr scope_identity
    contains freetext containstable freetexttable
    nvarchar varbinary binary datetime2 datetimeoffset'''),
};

bool _onlyReads(List<_Token> tokens, SqlDialect dialect) {
  final pg = dialect == SqlDialect.postgres;
  final end = tokens.indexWhere((t) => t.isSymbol(';'));
  if (end >= 0) {
    if (tokens.skip(end).any((t) => !t.isSymbol(';'))) return false;
    tokens = tokens.sublist(0, end);
  }
  if (tokens.isEmpty || tokens.first.kind != _Kind.word) return false;
  final first = tokens.first.text;
  if (!(pg
          ? const {'select', 'with', 'show', 'values', 'table', 'explain'}
          : const {'select', 'with'})
      .contains(first)) {
    return false;
  }

  bool symbol(int i, String s) =>
      i >= 0 && i < tokens.length && tokens[i].isSymbol(s);
  bool word(int i, Set<String> any) =>
      i >= 0 &&
      i < tokens.length &&
      tokens[i].kind == _Kind.word &&
      any.contains(tokens[i].text);

  /// Whether the name at [i] is a part of a WITH, with names for its columns:
  /// name (a, b) AS (SELECT …
  bool isCommonTable(int i) {
    if (!word(i - 1, const {'with', 'recursive'}) && !symbol(i - 1, ',')) {
      return false;
    }
    var n = i + 2;
    while (n < tokens.length &&
        (tokens[n].kind == _Kind.word ||
            tokens[n].kind == _Kind.name ||
            symbol(n, ','))) {
      n++;
    }
    if (!symbol(n, ')') || !word(n + 1, const {'as'})) return false;
    n += 2;
    if (word(n, const {'not'})) n++;
    if (word(n, const {'materialized'})) n++;
    // Without these it is "FROM a, f(x) AS (column type)", which calls f.
    return symbol(n, '(') &&
        (word(n + 1, const {'select', 'with'}) ||
            word(n + 1, const {'values'}) && symbol(n + 2, '('));
  }

  var depth = 0;
  for (final t in tokens) {
    if (t.isSymbol('(')) depth++;
    if (t.isSymbol(')') && --depth < 0) return false;
  }
  if (depth != 0) return false;

  for (final (i, t) in tokens.indexed) {
    if (t.kind != _Kind.word && t.kind != _Kind.name) {
      // PostgreSQL reads (x).f as f(x).
      if (pg && t.isSymbol('.') && (symbol(i - 1, ')') || symbol(i - 1, ']'))) {
        return false;
      }
      continue;
    }
    if (_dangerous.hasMatch(t.text)) return false;
    if (t.kind == _Kind.word) {
      if (_never.contains(t.text)) return false;
      if ((pg ? _neverPostgres : _neverSqlServer).contains(t.text)) return false;
      if (t.text == 'next' && word(i + 1, const {'value'})) return false;
    }
    if (!pg && symbol(i + 1, '.')) {
      // server.database.schema.table is on another server.
      var dots = 0;
      for (var n = i + 1;
          n < tokens.length &&
              (symbol(n, '.') ||
                  (tokens[n].kind == _Kind.word || tokens[n].kind == _Kind.name) &&
                      symbol(n - 1, '.'));
          n++) {
        if (symbol(n, '.')) dots++;
      }
      if (dots >= 3) return false;
    }
    if (!symbol(i + 1, '(')) continue;
    // A name in quotes, or of a schema, is not one of the known functions.
    if (symbol(i - 1, '.')) return false;
    if (word(i - 1, const {'as'})) continue; // A name for a table or a type.
    if (isCommonTable(i)) continue;
    if (t.kind == _Kind.name) return false;
    if (_inPlace[t.text] case final before?) {
      if (i > 0 && before.contains(tokens[i - 1].text)) continue;
      return false;
    }
    if (i == 0 && first == 'explain') continue;
    if (!_keywords.contains(t.text) &&
        !(pg ? _keywordsPostgres : _keywordsSqlServer).contains(t.text) &&
        !_functions[dialect]!.contains(t.text)) {
      return false;
    }
  }
  return true;
}
