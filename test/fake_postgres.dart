import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Stands in for a PostgreSQL server in tests. It does not understand SQL:
/// words in it say what to do, such as "slow", "boom", and "vanish".
class FakePostgres {
  FakePostgres._(this._server);
  final ServerSocket _server;
  int get port => _server.port;

  /// Every statement that came, with "simple" or "extended" before it.
  final List<String> log = [];
  bool tls = true;
  String password = 'pa55-word!';

  /// Sent instead of asking for the password: the code and the message.
  (String, String)? refuse;
  List<List<String?>> rows = [
    ['1', 'one'],
    ['2', null],
  ];

  /// Statements that wait to be cancelled.
  final _slow = <Completer<void>>[];
  final _sockets = <Socket>[];

  static Future<FakePostgres> start() async {
    final f = FakePostgres._(await ServerSocket.bind('127.0.0.1', 0));
    f._server.listen((s) => f._serve(s).catchError((_) {}));
    return f;
  }

  Future<void> stop() async {
    for (final s in _sockets) {
      s.destroy();
    }
    await _server.close();
  }

  Future<void> _serve(Socket plain) async {
    _sockets.add(plain);
    unawaited(plain.done.catchError((_) {}));
    var socket = plain;
    var input = _Input(plain);
    var first = await input.message(typed: false);
    if (_int(first.$2, 0) == 80877103) {
      socket.add(ascii.encode(tls ? 'S' : 'N'));
      if (!tls) return;
      await socket.flush();
      final secure = await SecureSocket.secureServer(
          plain,
          SecurityContext()
            ..useCertificateChainBytes(ascii.encode(_certificate))
            ..usePrivateKeyBytes(ascii.encode(_key)),
          bufferedData: input.release());
      _sockets.add(secure);
      unawaited(secure.done.catchError((_) {}));
      socket = secure;
      input = _Input(secure);
      first = await input.message(typed: false);
    }
    void send(String type, List<int> body) => socket.add([
          ...ascii.encode(type), ..._bytes(4, body.length + 4), ...body, //
        ]);
    void error(String code, String message, {String severity = 'ERROR'}) =>
        send('E', [
          for (final (k, v) in [('S', severity), ('V', severity), ('C', code), ('M', message)])
            ...[...ascii.encode(k), ...utf8.encode(v), 0],
          0,
        ]);
    var state = 'I';
    void ready() => send('Z', ascii.encode(state));

    if (refuse case (final code, final message)) {
      error(code, message, severity: 'FATAL');
      await socket.close();
      return;
    }
    send('R', _bytes(4, 3));
    final given = (await input.message()).$2;
    if (utf8.decode(given.sublist(0, given.length - 1)) != password) {
      error('28P01', 'password authentication failed for user "app"',
          severity: 'FATAL');
      await socket.close();
      return;
    }
    send('R', _bytes(4, 0));
    send('K', [..._bytes(4, 77), ..._bytes(4, 1234)]);
    ready();

    /// Returns false when it failed.
    Future<bool> run(String sql) async {
      final s = sql.trim().toLowerCase();
      void columns(List<String> names) => send('T', [
            ..._bytes(2, names.length),
            for (final n in names)
              ...[
                ...utf8.encode(n), 0, ..._bytes(4, 0), ..._bytes(2, 0), //
                ..._bytes(4, 25), ..._bytes(2, -1), ..._bytes(4, -1), ..._bytes(2, 0),
              ],
          ]);
      void row(List<String?> values) => send('D', [
            ..._bytes(2, values.length),
            for (final v in values)
              ...v == null ? _bytes(4, -1) : [..._bytes(4, utf8.encode(v).length), ...utf8.encode(v)],
          ]);
      void done(String tag) => send('C', [...ascii.encode(tag), 0]);
      if (s.contains('vanish')) {
        socket.destroy();
        return false;
      }
      if (s.contains('pg_cancel_backend(77)')) {
        for (final c in _slow) {
          if (!c.isCompleted) c.complete();
        }
      }
      if (s.contains('slow')) {
        final c = Completer<void>();
        _slow.add(c);
        await c.future;
        error('57014', 'canceling statement due to user request');
      } else if (s.contains('boom')) {
        error('42P01', 'relation "boom" does not exist');
      } else if (s.startsWith('begin')) {
        state = 'T';
        done('BEGIN');
        return true;
      } else if (s.startsWith('commit') || s.startsWith('rollback')) {
        state = 'I';
        done(s.startsWith('commit') ? 'COMMIT' : 'ROLLBACK');
        return true;
      } else if (s.contains('pg_backend_pid')) {
        columns(['pid']);
        row(['77']);
        done('SELECT 1');
        return true;
      } else if (s.startsWith('fetch') || s.startsWith('show')) {
        columns(['id', 'name']);
        final n = int.tryParse(RegExp(r'forward (\d+)').firstMatch(s)?[1] ?? '') ?? 99;
        rows.take(n).forEach(row);
        done('FETCH ${rows.length}');
        return true;
      } else {
        done(s.startsWith('delete') ? 'DELETE 3' : 'OK');
        return true;
      }
      if (state == 'T') state = 'E';
      return false;
    }

    var parsed = '';
    var failed = false;
    while (true) {
      final (type, body) = await input.message();
      switch (type) {
        case 'Q':
          final sql = utf8.decode(body.sublist(0, body.length - 1));
          log.add('simple: $sql');
          for (final s in sql.split(';')) {
            if (s.trim().isNotEmpty && !await run(s)) break;
          }
          ready();
        case 'P':
          final from = body.indexOf(0) + 1;
          parsed = utf8.decode(body.sublist(from, body.indexOf(0, from)));
          log.add('extended: $parsed');
          send('1', []);
        case 'B':
          send('2', []);
        case 'D':
          if (!parsed.toLowerCase().startsWith('show')) send('n', []);
        case 'E':
          failed = !await run(parsed);
        case 'C':
          if (!failed) send('3', []);
        case 'S':
          failed = false;
          ready();
        case 'X':
          return socket.destroy();
      }
    }
  }
}

List<int> _bytes(int size, int value) {
  final d = ByteData(8)..setInt64(0, value);
  return d.buffer.asUint8List().sublist(8 - size);
}

int _int(List<int> b, int at) =>
    ByteData.sublistView(Uint8List.fromList(b)).getInt32(at);

class _Input {
  _Input(Stream<List<int>> s) {
    _sub = s.listen((d) {
      _data.addAll(d);
      _wake();
    }, onDone: () {
      _over = true;
      _wake();
    }, onError: (_) {
      _over = true;
      _wake();
    });
  }
  late final StreamSubscription<List<int>> _sub;
  final List<int> _data = [];
  bool _over = false;
  Completer<void>? _more;
  void _wake() {
    _more?.complete();
    _more = null;
  }

  List<int> release() {
    _sub.pause();
    return _data;
  }

  Future<(String, List<int>)> message({bool typed = true}) async {
    final head = typed ? 5 : 4;
    while (true) {
      if (_data.length >= head) {
        final length = _int(_data, head - 4) + head - 4;
        if (_data.length >= length) {
          final type = typed ? String.fromCharCode(_data.first) : '';
          final body = _data.sublist(head, length);
          _data.removeRange(0, length);
          return (type, body);
        }
      }
      if (_over) throw const SocketException('closed');
      await (_more ??= Completer()).future;
    }
  }
}

// Made for these tests only. Nothing trusts it.
const _certificate = '''
-----BEGIN CERTIFICATE-----
MIIDJzCCAg+gAwIBAgIUAYgV6YWHJ6Nf3ZWU1xzxuMU6bCEwDQYJKoZIhvcNAQEL
BQAwFDESMBAGA1UEAwwJbG9jYWxob3N0MCAXDTI2MTIzMDEzNTYzMFoYDzIxMjYx
MjA2MTM1NjMwWjAUMRIwEAYDVQQDDAlsb2NhbGhvc3QwggEiMA0GCSqGSIb3DQEB
AQUAA4IBDwAwggEKAoIBAQDFP547XEivNMGkJLj0/1YQ5w5hdxcVf0Cml9K9BD3N
GFUweIPQV1aIgdRM+f8mxwCI2+1CP+yzynMekrYoDGfAsjUR4MLIpeYA1RraheOV
3VDAUMzVg0L/4QDs+fyxRId706GzgYXQ6gWrGCM0WHQAKbKDcPTeg3NcajY/3r2I
pibOKajUfGU+GxU6tOpQ/TMJb0k5JfR2IXTF0iC3LQWWgmUlJIVJY2Fq4c2pVdEi
WIcGLex9DIW8VeJmTGYCIygSv39OCxKPweZGy8Bd2kVALzT36TsJdhRmEPAV1QIn
+Ngx4AhRkG3Es/Cq6zC3bxVmgyQ9AmHKsJXL48D4LA3/AgMBAAGjbzBtMB0GA1Ud
DgQWBBROkVoIFimxGWpEPNkKIEZLhGhrXDAfBgNVHSMEGDAWgBROkVoIFimxGWpE
PNkKIEZLhGhrXDAPBgNVHRMBAf8EBTADAQH/MBoGA1UdEQQTMBGCCWxvY2FsaG9z
dIcEfwAAATANBgkqhkiG9w0BAQsFAAOCAQEAmBSG7DSHyGJCL+/JhszC0i8zAxNp
7NqsDmn8vprcPLAK2wbSCc/J6cCdCa2Z0SE8IkQyV3t9G6rbNFob00zy28YS0916
I/fYobzDhh/jOdjt0TySVmMIrUuk5au+WRiRcRCh9ndJHtX7lFo7WV+9++FI4Jmt
WUmXEMmQYm/effE7nW0tuPQZ5REbf9fu1Ij4WmPoUOlrq6zUwVqsy1fb9l+QwE/C
htz4z0FmgnZ1KTd4JunLenKk328xlj6I9c2qSK508eiPsRvKZNLvcVBpuqV+lbt3
vj0tbZ/k+WP4QXgep7kDlUPBu18b4Wu+QCDIoQuCuNL6uGAMOJmIJD3G1Q==
-----END CERTIFICATE-----
''';
const _key = '''
-----BEGIN PRIVATE KEY-----
MIIEvgIBADANBgkqhkiG9w0BAQEFAASCBKgwggSkAgEAAoIBAQDFP547XEivNMGk
JLj0/1YQ5w5hdxcVf0Cml9K9BD3NGFUweIPQV1aIgdRM+f8mxwCI2+1CP+yzynMe
krYoDGfAsjUR4MLIpeYA1RraheOV3VDAUMzVg0L/4QDs+fyxRId706GzgYXQ6gWr
GCM0WHQAKbKDcPTeg3NcajY/3r2IpibOKajUfGU+GxU6tOpQ/TMJb0k5JfR2IXTF
0iC3LQWWgmUlJIVJY2Fq4c2pVdEiWIcGLex9DIW8VeJmTGYCIygSv39OCxKPweZG
y8Bd2kVALzT36TsJdhRmEPAV1QIn+Ngx4AhRkG3Es/Cq6zC3bxVmgyQ9AmHKsJXL
48D4LA3/AgMBAAECggEACTvdMHI1hN43YnPFpNJ/OPNYHP/yOLNoV2QsHWUhb4SA
GHDL2uj7yBAr3B6n7yzJvZ5uEPflINWNZhUAKgfKo560FU4sUDBUAB35z9kMumtN
6HLf4+7tKAVkgbOCPNo0bXuOylR56znJYiUTINQzOf65uKWFERWeROlD+OF4hfkM
NeBs4Yt/ufe+iIHhWHVlOroTkXBDASlTkf8HR36KWFLlzRwO3wzsPJjIJ8HnevFg
588eLYgXHWDERYMNL47WAwueEhZi4kF5yuIqkrQPtZsZNVNejGYoJslvtR3/xLmD
ASQZ80QZ2tQ4n0qaCHd3xyfQOCLmsSBdTtdNAN8BIQKBgQDhxwrDF7Uhrhr+h0i4
+YIhM1kIUonLlx8yMvZ+73zX6NmNzla7tGMN3Xsz/CKPVD5enjSJGYlXzvUtzWTE
v67/g4+c6PUKHmAquLZcFOt5SmtgzIxvcWFwvrnrOrXFGv8qU2QZEQ4eJicRnQV+
9kmL878yeWSXUsrxL5JhGbywuwKBgQDfpvFGXZ9wf7CcL+IxJYVGj7hF8qPMoebU
fJzG85f+YMoKZ6u+pF8tCtACGdYzDHHzklxZ/TCvToOdCxwj4P3fpBQWp3e+9duN
zIBo4pR6YavlfWvTSkD8Bf9dF2RBKZKRRwcxDptABYLncGxtE3ZJ0EEo1wxdqF9D
4lu7+Xg1jQKBgQDMIP6M9wFQKy7C06Ofgg7yX49uo9lr1f1hkIwmpfZ061TPDjCC
0wv/vDCpBpxkhCFDwLv0/L6dQkOQHrSt4jShVdxhXIo3lNETrx9JT6y6Y9uDkEyk
cZlMq1RC5jjztX3gUbcdprrh7VLDbPlMGfbS7xT92J1m53cO6xjoa7GbAwKBgDaG
0wgex0J8Pyi1G+ZziVy8qWaUU48OYeKoRujSdtoT6u5CfELMfE/U9QWuGuTzQczq
gA2IhxgWgkwFa2Tr87lUnXkwdydddZvKofvwUdbMfUZEH8exsMpBBBNEIrMoWY2F
zaEOOJeRQGsAo86sEgjI9znnxCIJbMB2LXtUxRP5AoGBANLLO6A4A5v4EwIcTMpm
vfAHieF6JFD9QwFGLjumkyWjYuSA5DNNdhcPXFlclRKBbEY3vIrBzTqBQ20NmwK6
ldeyvlRpF7ghHArFkWiFKrJNL8g5ushv9WD8Oxtlf2tB4rY2KjI9OhCVckzriRRj
76cavMgA3WeOE+NWKDqROY95
-----END PRIVATE KEY-----
''';
