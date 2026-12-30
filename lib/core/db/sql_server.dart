import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../windows_job.dart';
import 'database.dart';
import 'sql_check.dart';
import 'windows_event.dart';

/// Talks to SQL Server through the client that is part of Windows, in a hidden
/// PowerShell that runs the fixed [_script]. Connections and SQL go to it only
/// through its input, one line of JSON each.
class SqlServerHelpers {
  final List<_Helper> _idle = [];
  final Set<_Helper> _busy = {};
  bool _closed = false;

  Future<DbResult> run(
      DbConnection c, String password, DbRequest request) async {
    if (_closed) throw DbException('The app is closing.');
    _Helper? h;
    while (h == null && _idle.isNotEmpty) {
      final next = _idle.removeLast();
      if (!next.ended) h = next;
    }
    h ??= await _Helper.start();
    h.rest?.cancel();
    if (_closed) {
      h.kill();
      throw DbException('The app is closing.');
    }
    _busy.add(h);
    try {
      return await _run(h, c, password, request);
    } finally {
      _busy.remove(h);
      if (!h.ended) {
        final done = h;
        _idle.add(done);
        done.rest = Timer(const Duration(minutes: 2), () {
          _idle.remove(done);
          done.kill();
        });
      }
    }
  }

  void close() {
    _closed = true;
    for (final h in [..._idle, ..._busy]) {
      h.rest?.cancel();
      h.kill();
    }
    _idle.clear();
  }

  Future<DbResult> _run(
      _Helper h, DbConnection c, String password, DbRequest r) async {
    const dialect = SqlDialect.sqlServer;
    final sql = r.sql.join('\n;\n');
    final transaction = r.read || !needsNoTransaction(sql, dialect);
    final j = await h.ask({
      'source': dataSource(c),
      'database': c.database,
      'windows': c.windowsSignIn,
      'user': c.user,
      'password': password,
      'encrypt': c.encrypt,
      'trust': c.trustCertificate,
      'sql': sql,
      'read': r.read,
      'tran': transaction,
      'rows': r.maxRows,
      'ms': r.timeout.inMilliseconds,
    }, r);
    final began = j['began'] == true;
    if (!began && j['stopped'] != null) {
      throw DbException('Stopped before anything was run.');
    }
    final error = j['error'] as Map?;
    if (!began && error != null) throw DbException(_connectProblem(c, error));

    // A batch can end its transaction by itself, and then all bets are off.
    final own = hasWord(sql, dialect, const {'commit'});
    final after = r.read
        ? ''
        : j['undone'] == true && transaction && !own
            ? ' Nothing was changed.'
            : ' $unknownOutcome';
    switch (j['stopped']) {
      case 'user':
        throw DbException('Stopped by the user.$after');
      case 'time':
        throw DbException('Stopped: it ran longer than '
            '${r.timeout.inSeconds} seconds.$after');
    }
    if (error != null) {
      final lost = error['lost'] == true;
      final numbers = error['numbers'] as List;
      throw DbException(lost
          ? 'The connection to the server was lost.$after'
          : 'The server answered: ${asSentence('${error['message']}')}'
              '${numbers.contains(226) ? ' Run this statement alone, without '
                  'others.' : ''}$after');
    }
    final affected = j['affected'] as int;
    return DbResult(
      [
        for (final t in j['tables'] as List)
          DbTable(
            (t['columns'] as List).cast<String>(),
            [for (final row in t['rows'] as List) (row as List).cast<String?>()],
            more: t['more'] == true,
          ),
      ],
      affected: affected < 0 ? null : affected,
      note: switch (j['open']) {
        _ when r.read || !transaction => '',
        0 => 'The SQL ended its transaction by itself. What it did after that '
            'was saved at once.',
        _ => '',
      },
    );
  }

  /// Names TCP, because otherwise the client also tries named pipes, and its
  /// errors are about those.
  static String dataSource(DbConnection c) {
    final s = c.server;
    if (s.startsWith('(') || s.contains(':') && !s.contains('::')) return s;
    return 'tcp:$s${c.port == null ? '' : ',${c.port}'}';
  }

  static String _connectProblem(DbConnection c, Map error) {
    final numbers = (error['numbers'] as List).cast<int>();
    bool any(Set<int> these) => numbers.any(these.contains);
    final text = error['message'].toString();
    // Problems with the certificate, as Windows numbers them.
    if (any(const {
      -2146893019, -2146893022, -2146893017, -2146893016, -2146893018, //
      -2146762487, -2146762481, -2146762495, -2146885613, -2146869232,
    })) {
      return DbProblem.certificate;
    }
    if (any(const {20}) || text.contains('does not support encryption')) {
      return DbProblem.noEncryption;
    }
    if (any(const {4060, 911})) return DbProblem.noDatabase(c);
    if (any(const {18456})) return DbProblem.wrongUser;
    if (any(const {18452})) {
      return 'The server does not accept this Windows user, or allows only '
          'Windows sign-in. Check "Sign-in".';
    }
    if (any(const {18487, 18488})) {
      return 'The password of this user has expired. Change it at the server.';
    }
    if (any(const {11001, 11004})) return DbProblem.notFound(c);
    if (any(const {26})) {
      return 'The instance in "Server" was not found. Check its name, or enter '
          'its port instead: the service SQL Server Browser may be off there, '
          'or a firewall blocks it (UDP port 1434).';
    }
    if (any(const {10053, 10054})) return DbProblem.hungUp;
    if (any(const {10060, 10061, 10051, 10065, 258, -2, 1225, 53, 2, 40, -1})) {
      return DbProblem.noAnswer(c);
    }
    return 'The connection failed. $text';
  }
}

class _Helper {
  _Helper._(this._process, this._job, this._ready, this._cancel);
  final Process _process;
  final WindowsJob? _job;

  /// Says that there is something to read. A program that begins to read before
  /// that never gets it, because of the kind of pipe that Dart makes.
  final WindowsEvent _ready;
  final WindowsEvent _cancel;
  Completer<void>? _taken;
  bool ended = false;
  Timer? rest;
  int _next = 0;
  Completer<Map<String, dynamic>>? _answer;
  bool _began = false;

  static Future<_Helper> start() async {
    final ready = WindowsEvent(resets: true);
    final cancel = WindowsEvent();
    final Process process;
    try {
      process = await Process.start('powershell.exe', [
        '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', //
        '-Command', _script,
      ], environment: {
        'DATS_CODING_READY': ready.name,
        'DATS_CODING_CANCEL': cancel.name,
        'DATS_CODING_APP': '$pid',
      });
    } on ProcessException catch (e) {
      ready.close();
      cancel.close();
      throw DbException('Windows PowerShell could not start: ${e.message}');
    }
    final h = _Helper._(
        process, WindowsJob.around(process.pid), ready, cancel);
    unawaited(process.stdin.done.catchError((_) {}));
    unawaited(process.stderr.drain<void>().catchError((_) {}));
    process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(h._line, onError: (_) {});
    unawaited(process.exitCode.then((_) {
      h.ended = true;
      h._job?.close();
      h._ready.close();
      h._cancel.close();
      h._finish({
        'began': h._began,
        'error': {
          'message': 'The helper program ended.',
          'numbers': <int>[],
          'lost': true,
        },
      });
    }));
    return h;
  }

  void _line(String line) {
    final Object? j;
    try {
      j = jsonDecode(line);
    } on FormatException {
      return;
    }
    if (j is! Map<String, dynamic>) return;
    if (j['next'] == true) _taken?.complete();
    if (j['id'] != _next) return;
    if (j['began'] == true) _began = true;
    if (j['done'] == true) _finish({...j, 'began': _began});
  }

  void _finish(Map<String, dynamic> j) {
    final a = _answer;
    _answer = null;
    if (a != null && !a.isCompleted) a.complete(j);
  }

  Future<Map<String, dynamic>> ask(
      Map<String, dynamic> request, DbRequest r) async {
    final id = ++_next;
    _began = false;
    final answer = _answer = Completer();

    /// Without an answer the helper is of no use any more.
    void giveUp(String why) {
      if (answer.isCompleted) return;
      kill();
      _finish({'began': _began, 'stopped': why});
    }

    Timer? late;
    // It ends by itself after its own limits; this is in case it hangs.
    final limit = Timer(r.timeout + const Duration(seconds: 30),
        () => giveUp('time'));
    _cancel.reset();
    unawaited(_send(utf8.encode('${jsonEncode({'id': id, ...request})}\n'))
        .catchError((_) {})); // Its end is seen elsewhere.
    unawaited(r.cancel?.then((_) {
      if (answer.isCompleted || ended) return;
      _cancel.set();
      late = Timer(const Duration(seconds: 6), () => giveUp('user'));
    }));
    try {
      return await answer.future;
    } finally {
      limit.cancel();
      late?.cancel();
    }
  }

  /// In pieces that fit in the pipe, each after the one before was read.
  Future<void> _send(List<int> bytes) async {
    const size = 1024;
    for (var i = 0; i < bytes.length && !ended; i += size) {
      final last = i + size >= bytes.length;
      final taken = _taken = Completer();
      _process.stdin.add(bytes.sublist(i, last ? bytes.length : i + size));
      await _process.stdin.flush();
      if (ended) return;
      _ready.set();
      if (!last) await taken.future;
    }
  }

  void kill() {
    ended = true;
    if (!(_job?.terminate() ?? false)) _process.kill();
  }
}

/// Has no double quotes, because it is given as an argument. It holds nothing
/// about any connection.
const _script = r'''
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
Add-Type -AssemblyName System.Data, System.Web.Extensions
$json = New-Object Web.Script.Serialization.JavaScriptSerializer
$json.MaxJsonLength = [int]::MaxValue
$utf8 = New-Object Text.UTF8Encoding $false
$in = [Console]::OpenStandardInput()
$out = New-Object IO.StreamWriter([Console]::OpenStandardOutput(), $utf8)
$out.AutoFlush = $true
$culture = [Globalization.CultureInfo]::InvariantCulture
$app = [Diagnostics.Process]::GetProcessById($env:DATS_CODING_APP)
$ready = [Threading.EventWaitHandle]::OpenExisting($env:DATS_CODING_READY)
$cancel = [Threading.EventWaitHandle]::OpenExisting($env:DATS_CODING_CANCEL)
$script:stopped = $null
$script:until = $null

# The serializer cannot take the objects that New-Object wraps.
function Send($o) { $out.WriteLine($json.Serialize($o)) }

function Receive {
  $all = New-Object IO.MemoryStream
  $part = [byte[]]::new(4096)
  while ($true) {
    while (-not $ready.WaitOne(500)) { if ($app.HasExited) { [Environment]::Exit(0) } }
    $n = $in.Read($part, 0, $part.Length)
    if ($n -eq 0) { [Environment]::Exit(0) }
    $all.Write($part, 0, $n)
    if ($part[$n - 1] -eq 10) { return $utf8.GetString($all.ToArray()) }
    Send @{ next = $true }
  }
}

# Waits for a task. Meanwhile it sees the time limit, a cancel, and the end of
# the app.
function Await($task, $command) {
  while (-not $task.IsCompleted) {
    if ([Threading.Tasks.Task]::WaitAny([Threading.Tasks.Task[]]@($task), 50) -eq 0) { break }
    if ($app.HasExited) { [Environment]::Exit(0) }
    if ($cancel.WaitOne(0)) { Halt 'user' $command }
    if ([DateTime]::UtcNow -ge $script:until) {
      if ($script:stopped) { [Environment]::Exit(1) }
      Halt 'time' $command
    }
  }
  # The comma keeps PowerShell from taking a reader apart.
  , $task.GetAwaiter().GetResult()
}

function Halt($why, $command) {
  if ($script:stopped) { return }
  $script:stopped = $why
  $script:until = [DateTime]::UtcNow.AddSeconds(5)
  if ($command) { $command.Cancel() }
}

function Text($reader, $i) {
  if ($reader.IsDBNull($i)) { return $null }
  try { $v = $reader.GetValue($i) } catch {
    try { $v = $reader.GetProviderSpecificValue($i) } catch { return '(this type cannot be shown)' }
  }
  if ($v -is [byte[]]) {
    $n = [Math]::Min(64, $v.Length)
    $s = '0x' + [BitConverter]::ToString($v, 0, $n).Replace('-', '')
    if ($v.Length -gt 64) { $s += '... (' + $v.Length + ' bytes)' }
    return $s
  }
  if ($v -is [DateTime]) {
    if ($reader.GetDataTypeName($i) -eq 'date') { return $v.ToString('yyyy-MM-dd', $culture) }
    return $v.ToString('yyyy-MM-dd HH:mm:ss.FFFFFFF', $culture)
  }
  if ($v -is [DateTimeOffset]) { return $v.ToString('yyyy-MM-dd HH:mm:ss.FFFFFFF zzz', $culture) }
  if ($v -is [double] -or $v -is [single]) { return $v.ToString('R', $culture) }
  $s = [Convert]::ToString($v, $culture)
  if ($s.Length -gt 5000) { $s = $s.Substring(0, 5000) + '... (' + $s.Length + ' characters)' }
  $s
}

function Exec($connection, $sql) {
  $c = $connection.CreateCommand()
  $c.CommandText = $sql
  $c.CommandTimeout = 5
  $c.ExecuteScalar()
}

function Answer($q) {
  $r = @{ id = $q['id']; done = $true; affected = -1 }
  $tables = [Collections.ArrayList]::new()
  $r['tables'] = $tables
  $script:stopped = $null
  $script:until = [DateTime]::UtcNow.AddSeconds(15)
  $cn = New-Object Data.SqlClient.SqlConnection
  $began = $false
  try {
    $b = New-Object Data.SqlClient.SqlConnectionStringBuilder
    $b['Data Source'] = $q['source']
    $b['Initial Catalog'] = $q['database']
    if ($q['windows']) { $b['Integrated Security'] = $true } else {
      $b['User ID'] = $q['user']
      $b['Password'] = $q['password']
    }
    $b['Encrypt'] = $q['encrypt']
    $b['TrustServerCertificate'] = $q['trust']
    $b['Connect Timeout'] = 10
    $b['ConnectRetryCount'] = 0
    $b['Pooling'] = $false
    $b['Application Name'] = 'DATS Coding'
    $cn.ConnectionString = $b.ConnectionString
    $null = Await $cn.OpenAsync() $null
    if ($script:stopped) { throw 'Stopped' }
    $began = $true
    Send @{ id = $q['id']; began = $true }
    if ($q['tran']) { $null = Exec $cn 'SET XACT_ABORT ON; BEGIN TRANSACTION' }
    $script:until = [DateTime]::UtcNow.AddMilliseconds($q['ms'])
    $cmd = $cn.CreateCommand()
    $cmd.CommandText = $q['sql']
    $cmd.CommandTimeout = 0
    $rd = Await $cmd.ExecuteReaderAsync() $cmd
    try {
      do {
        if ($rd.FieldCount -gt 0) {
          $rows = [Collections.ArrayList]::new()
          $names = @(for ($i = 0; $i -lt $rd.FieldCount; $i++) { $rd.GetName($i) })
          $names = [string[]]$names
          $t = @{ columns = $names; rows = $rows; more = $false }
          $null = $tables.Add($t)
          while (Await $rd.ReadAsync() $cmd) {
            if ($rows.Count -ge $q['rows']) {
              $t['more'] = $true
              if ($q['read']) { break }
              continue
            }
            $row = [string[]]::new($rd.FieldCount)
            for ($i = 0; $i -lt $rd.FieldCount; $i++) {
              $v = Text $rd $i
              if ($null -ne $v) { $row[$i] = [string]$v }
            }
            $null = $rows.Add($row)
          }
          if ($q['read'] -and $t['more']) { $cmd.Cancel(); break }
        }
      } while (Await $rd.NextResultAsync() $cmd)
    } finally {
      try { $rd.Dispose() } catch { if (-not $q['read']) { throw } }
    }
    $r['affected'] = [int]$rd.RecordsAffected
    if ($script:stopped) { throw 'Stopped' }
    if ($q['tran'] -and -not $q['read']) {
      $open = [int](Exec $cn 'SELECT @@TRANCOUNT')
      $r['open'] = $open
      if ($open -gt 1) { throw 'The SQL began a transaction that it did not commit.' }
      if ($open -eq 1) { $null = Exec $cn 'COMMIT' }
    }
    $script:stopped = $null
  } catch {
    $numbers = [Collections.ArrayList]::new()
    $e = $_.Exception
    $message = $e.Message
    $lost = $began -and $cn.State -ne 'Open'
    while ($e) {
      if ($e -is [Data.SqlClient.SqlException]) {
        $message = $e.Message
        foreach ($x in $e.Errors) {
          $null = $numbers.Add([int]$x.Number)
          if ($x.Class -ge 20) { $lost = $true }
        }
      }
      if ($e -is [ComponentModel.Win32Exception]) { $null = $numbers.Add([int]$e.NativeErrorCode) }
      $e = $e.InnerException
    }
    $r['error'] = @{ message = [string]$message; numbers = $numbers; lost = [bool]$lost }
  } finally {
    if ($began) {
      try {
        $null = Exec $cn 'IF @@TRANCOUNT > 0 ROLLBACK'
        $r['undone'] = $true
      } catch { }
    }
    try { $cn.Dispose() } catch { }
    if ($script:stopped) { $r['stopped'] = $script:stopped }
  }
  Send $r
}

while ($true) { Answer $json.DeserializeObject((Receive)) }
''';
