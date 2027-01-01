// Stands in for Claude Code in tests. It is run as a program, in the project
// folder; "fake.json" there says how it behaves, and "fake.log" gets what it
// was started with and sent.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

final _log = File('fake.log');
void _note(Object o) =>
    _log.writeAsStringSync('${jsonEncode(o)}\n', mode: FileMode.append);
void _out(Map<String, dynamic> m) => stdout.writeln(jsonEncode(m));

Future<void> main(List<String> args) async {
  final config = File('fake.json').existsSync()
      ? jsonDecode(File('fake.json').readAsStringSync()) as Map
      : const {};
  if (args.first == 'auth') {
    stdout.write(jsonEncode({
      'loggedIn': config['auth'] != 'none',
      'authMethod': config['auth'] ?? 'claude.ai',
      'apiProvider': config['provider'] ?? 'firstParty',
      'email': 'private@example.com',
    }));
    await stdout.flush();
    exit(config['auth'] == 'none' ? 1 : 0);
  }
  if (args.first == '--help') {
    stdout.write('--permission-mode (choices: "auto", "manual") --fork-session --system-prompt-snapshot');
    return;
  }
  _note({'args': args, 'env': [...Platform.environment.keys]});
  if (config['start'] == 'crash') {
    stderr.write('cannot start today');
    await stderr.flush();
    exit(3);
  }
  final resumed = args.contains('--resume');
  final session = args.contains('--fork-session')
      ? '22222222-2222-4222-8222-222222222222'
      : config['session'] ?? 's1';
  if (resumed && config['resume'] == 'gone') {
    _out({
      'type': 'result',
      'subtype': 'error_during_execution',
      'is_error': true,
      'errors': ['No conversation found with session ID: s1'],
      'session_id': 'not-this-one',
    });
    await stdout.flush();
    stderr.write('No conversation found with session ID: s1');
    await stderr.flush();
    exit(1);
  }
  final waiting = <String, Completer<Map>>{};
  var mode = args[args.indexOf('--permission-mode') + 1];
  if (mode == 'manual' || config['modes'] == 'no') mode = 'default';
  Map? hook;
  var interrupted = Completer<void>();
  var n = 0;

  void text(String s) {
    final id = 'm${n++}';
    void event(Map<String, dynamic> e) =>
        _out({'type': 'stream_event', 'event': e, 'parent_tool_use_id': null});
    event({'type': 'message_start', 'message': {'id': id}});
    event({'type': 'content_block_start', 'content_block': {'type': 'text'}});
    for (final part in s.split(' ').indexed) {
      event({
        'type': 'content_block_delta',
        'delta': {
          'type': 'text_delta',
          'text': '${part.$1 == 0 ? '' : ' '}${part.$2}',
        },
      });
    }
    _out({
      'type': 'assistant',
      'parent_tool_use_id': null,
      'uuid': 'aaaaaaaa-0000-4000-8000-${'$n'.padLeft(12, '0')}',
      'message': {'id': id, 'content': [{'type': 'text', 'text': s}]},
    });
    event({'type': 'message_stop'});
  }

  void use(String id, String name, Map input, {String? parent}) => _out({
        'type': 'assistant',
        'parent_tool_use_id': parent,
        'message': {
          'id': 'm${n++}',
          'content': [
            {'type': 'tool_use', 'id': id, 'name': name, 'input': input},
          ],
        },
      });
  void used(String id, String result, {bool error = false, String? parent}) =>
      _out({
        'type': 'user',
        'parent_tool_use_id': parent,
        'message': {
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': id,
              'content': result,
              'is_error': error,
            },
          ],
        },
      });
  Future<Map> ask(String id, String name, Map input) {
    final reply = waiting['r_$id'] = Completer();
    _out({
      'type': 'control_request',
      'request_id': 'r_$id',
      'request': {
        'subtype': 'can_use_tool',
        'tool_name': name,
        'input': input,
        'tool_use_id': id,
      },
    });
    return reply.future;
  }

  /// Asks the hook of the app, and then the app, as far as the mode needs it.
  Future<Map> may(String id, String name, Map input) async {
    var must = mode == 'default' || name == 'ExitPlanMode' ||
        name == 'AskUserQuestion';
    if (hook != null && RegExp('^(${hook['matcher']})\$').hasMatch(name)) {
      final reply = waiting['h_$id'] = Completer();
      _out({
        'type': 'control_request',
        'request_id': 'h_$id',
        'request': {
          'subtype': 'hook_callback',
          'callback_id': hook['hookCallbackIds'][0],
          'input': {'tool_name': name, 'tool_input': input},
        },
      });
      final h = await reply.future;
      must |= h['hookSpecificOutput']?['permissionDecision'] == 'ask';
    }
    if (must) return ask(id, name, input);
    return {'behavior': 'allow', 'updatedInput': input};
  }

  /// Calls a tool server that is inside the app.
  Future<Map> mcp(String id, String method, [Map params = const {}]) async {
    final reply = waiting['m_$id'] = Completer();
    _out({
      'type': 'control_request',
      'request_id': 'm_$id',
      'request': {
        'subtype': 'mcp_message',
        'server_name': 'dats_coding_databases',
        'message': {
          'jsonrpc': '2.0', 'id': n++, 'method': method, 'params': params, //
        },
      },
    });
    return (await reply.future)['mcp_response'] as Map? ?? {};
  }

  void done({String? error, String subtype = 'success', int? status}) => _out({
        'type': 'result',
        'subtype': subtype,
        'is_error': error != null,
        'api_error_status': status,
        'result': error ?? 'ok',
        'session_id': session,
      });

  Future<void> turn(String prompt) async {
    interrupted = Completer();
    _out({
      'type': 'system',
      'subtype': 'init',
      'session_id': session,
      'model': 'fake',
      'apiKeySource': config['key'] ?? 'none',
      'permissionMode': mode,
    });
    final words = prompt.split(' ');
    switch (words.first) {
      case 'use':
        final id = 't${n++}';
        final Map input =
            jsonDecode(prompt.substring(5 + words[1].length));
        use(id, words[1], input);
        final r = await may(id, words[1], input);
        if (r['behavior'] == 'allow') {
          for (final u in (r['updatedPermissions'] as List?) ?? const []) {
            if (u['type'] != 'setMode') continue;
            mode = u['mode'];
            _out({
              'type': 'system', 'subtype': 'status', 'permissionMode': mode, //
            });
          }
          used(id, 'did it');
          text('Done.');
        } else {
          used(id, r['message'], error: true);
          text('Not done.');
        }
        done();
      case 'write' || 'edit' || 'read' || 'run' || 'ask':
        final id = 't${n++}';
        final Map input = jsonDecode(
            prompt.substring(words.first.length).split('\n').first);
        final name = switch (words.first) {
          'write' => 'Write',
          'edit' => 'Edit',
          'read' => 'Read',
          'run' => 'Bash',
          _ => 'AskUserQuestion',
        };
        use(id, name, input);
        final r = await may(id, name, input);
        if (r['behavior'] == 'allow') {
          final i = r['updatedInput'] as Map;
          if (name == 'Write') {
            File(i['file_path']).writeAsStringSync(i['content']);
          } else if (name == 'Edit') {
            final f = File(i['file_path']);
            f.writeAsStringSync(f
                .readAsStringSync()
                .replaceFirst(i['old_string'], i['new_string']));
          }
          used(id, 'did it');
          text('Done.');
        } else {
          used(id, r['message'], error: true);
          text('Not done.');
        }
        done();
      case 'db':
        final Map call = jsonDecode(prompt.substring(3));
        await mcp('hello', 'initialize', {'protocolVersion': '2025-06-18'});
        await mcp('list', 'tools/list');
        await mcp('odd', 'resources/list');
        final id = 'd${n++}';
        use(id, 'mcp__dats_coding_databases__${call['name']}',
            call['arguments']);
        final r = await mcp(id, 'tools/call', {
          ...call,
          if (config['meta'] != 'no') '_meta': {'claudecode/toolUseId': id},
        });
        final result = r['result'] as Map;
        final said = result['content'][0]['text'] as String;
        used(id, said, error: result['isError'] == true);
        text('Got: $said');
        done();
      case 'phases':
        // Like the real one, with time to look in between.
        Future<void> wait() =>
            Future<void>.delayed(const Duration(milliseconds: 300));
        void stream(Map e) => _out({
              'type': 'stream_event', 'event': e, 'parent_tool_use_id': null, //
            });
        void piece(Map d) => stream({'type': 'content_block_delta', 'delta': d});
        _out({'type': 'system', 'subtype': 'status', 'status': 'compacting'});
        await wait();
        _out({
          'type': 'system', 'subtype': 'api_retry', //
          'attempt': 2, 'max_retries': 10,
        });
        await wait();
        stream({'type': 'message_start', 'message': {'id': 'p1'}});
        await wait();
        stream({'type': 'content_block_start', 'content_block': {'type': 'thinking'}});
        piece({'type': 'thinking_delta', 'thinking': 'hm'});
        await wait();
        stream({
          'type': 'content_block_start',
          'content_block': {'type': 'tool_use', 'id': 'p', 'name': 'Write'},
        });
        await wait();
        final file = jsonEncode('${Directory.current.path}\\lib\\a.dart');
        piece({
          'type': 'input_json_delta',
          'partial_json': '{"file_path":$file,"content":"a\\nb\\nc',
        });
        await wait();
        use('h', 'Task', {'description': 'look around'});
        await wait();
        use('h1', 'Read', {'file_path': 'x.txt'}, parent: 'h');
        await wait();
        used('h', 'found it');
        await wait();
        text('Hello');
        await wait();
        done();
      case 'withdraw':
        use('w', 'Bash', {'command': 'x'});
        unawaited(ask('w', 'Bash', {'command': 'x'}));
        _out({'type': 'control_cancel_request', 'request_id': 'r_w'});
        text('Never mind.');
        done();
      case 'slow':
        text('Working on it');
        await interrupted.future;
        if (words.last == 'deaf') return;
        done(error: 'interrupted', subtype: 'error_during_execution');
      case 'crash':
        text('Oh');
        await stdout.flush();
        stderr.write('it broke');
        await stderr.flush();
        exit(3);
      case 'bad':
        stdout.writeln('this is not JSON');
        stdout.writeln('{"type":"assistant","message":7}');
        stdout.writeln('{"type":"something_new"}');
        stdout.writeln('[1]');
        await stdout.flush();
        stdout.add([0xff, 0xfe, 10]);
        _out({
          'type': 'control_request',
          'request_id': 'odd',
          'request': {'subtype': 'odd'},
        });
        text('Still fine: ümlaut ✓');
        done();
      case 'fail':
        done(
            error: words.skip(2).join(' '), status: int.tryParse(words[1]));
      case 'helper':
        use('h', 'Task', {'description': 'look around'});
        use('h1', 'Read', {'file_path': 'x.txt'}, parent: 'h');
        used('h1', 'inner', parent: 'h');
        used('h', 'found it');
        done();
      default:
        text('You said $prompt');
        done();
    }
  }

  await for (final line
      in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    final j = jsonDecode(line) as Map;
    _note(j);
    switch (j['type']) {
      case 'user':
        final content = j['message']['content'];
        unawaited(turn(
            content is List ? content.last['text'] ?? 'an image' : content));
      case 'control_response':
        waiting[j['response']['request_id']]?.complete(j['response']['response'] ?? {});
      case 'control_request':
        final request = j['request'];
        if (request['subtype'] == 'initialize') {
          hook = request['hooks']?['PreToolUse']?[0];
        }
        if (request['subtype'] == 'set_permission_mode') {
          if (config['modes'] == 'no') {
            _out({
              'type': 'control_response',
              'response': {
                'subtype': 'error',
                'request_id': j['request_id'],
                'error': 'auto mode is not available for your plan',
              },
            });
            continue;
          }
          mode = request['mode'];
        }
        if (j['request']['subtype'] == 'interrupt') {
          for (final w in waiting.values) {
            if (!w.isCompleted) w.complete({'behavior': 'deny', 'message': ''});
          }
          if (!interrupted.isCompleted) interrupted.complete();
        }
        _out({
          'type': 'control_response',
          'response': {
            'subtype': 'success',
            'request_id': j['request_id'],
            'response': {},
          },
        });
    }
  }
  await stdout.flush();
  exit(0);
}
