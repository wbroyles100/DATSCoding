import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// A stand-in for LM Studio's server. Each chat request takes the next entry
/// of [replies], a list of streamed chunks.
class FakeServer {
  FakeServer._(this._server);
  final HttpServer _server;
  final List<List<Map<String, dynamic>>> replies = [];
  final List<Map<String, dynamic>> requests = [];
  String? wantToken;
  bool native = true;

  /// Leaves the reply open after its chunks, as a slow model would.
  bool hang = false;
  bool dropEarly = false;

  late final String url = 'http://127.0.0.1:${_server.port}';

  static Future<FakeServer> start([int port = 0]) async {
    final f = FakeServer._(await HttpServer.bind('127.0.0.1', port));
    f._server.listen(f._handle);
    return f;
  }

  Future<void> close() => _server.close(force: true);

  /// Takes no more connections, but keeps the ones that are there.
  Future<void> leave() async => unawaited(_server.close());

  static Map<String, dynamic> text(String t) => {
        'choices': [
          {'index': 0, 'delta': {'content': t}},
        ],
      };
  static Map<String, dynamic> thinking(String t) => {
        'choices': [
          {'index': 0, 'delta': {'reasoning_content': t}},
        ],
      };
  static Map<String, dynamic> finish(String why) => {
        'choices': [
          {'index': 0, 'delta': {}, 'finish_reason': why},
        ],
      };

  /// A tool call split over several chunks, as LM Studio streams it.
  static List<Map<String, dynamic>> call(
      int index, String id, String name, Object args) {
    final json = args is String ? args : jsonEncode(args);
    final mid = json.length ~/ 2;
    Map<String, dynamic> chunk(Map<String, dynamic> c) => {
          'choices': [
            {
              'index': 0,
              'delta': {
                'tool_calls': [
                  {'index': index, ...c},
                ],
              },
            },
          ],
        };
    return [
      chunk({
        'id': id,
        'type': 'function',
        'function': {'name': name, 'arguments': ''},
      }),
      chunk({'function': {'arguments': json.substring(0, mid)}}),
      chunk({'function': {'arguments': json.substring(mid)}}),
    ];
  }

  Future<void> _handle(HttpRequest r) async {
    final res = r.response;
    void json(Object o, [int status = 200]) {
      res.statusCode = status;
      res.headers.contentType = ContentType.json;
      res.write(jsonEncode(o));
    }

    try {
      if (wantToken != null &&
          r.headers.value('authorization') != 'Bearer $wantToken') {
        json({'error': {'message': 'missing token'}}, 401);
      } else if (r.uri.path == '/api/v1/models' && native) {
        json({
          'models': [
            {
              'type': 'embedding', 'key': 'nomic', 'display_name': 'Nomic',
              'loaded_instances': [], 'max_context_length': 2048,
            },
            {
              'type': 'llm', 'key': 'a/other', 'display_name': 'Other',
              'loaded_instances': [], 'max_context_length': 8192,
              'capabilities': {'vision': false, 'trained_for_tool_use': false},
            },
            {
              'type': 'llm', 'key': 'qwen/qwen4-35b-a3b',
              'display_name': 'Qwen4 35B A3B',
              'loaded_instances': [
                {
                  'id': 'qwen/qwen4-35b-a3b',
                  'config': {'context_length': 32768},
                },
              ],
              'max_context_length': 1048576,
              'capabilities': {
                'vision': true,
                'trained_for_tool_use': true,
                'reasoning': {
                  'allowed_options': ['off', 'low', 'high', 'xhigh'],
                  'default': 'high',
                },
              },
            },
          ],
        });
      } else if (r.uri.path == '/v1/models') {
        json({'data': [{'id': 'm1'}, {'id': 'text-embedding-x'}]});
      } else if (r.uri.path == '/v1/chat/completions') {
        requests.add(jsonDecode(await utf8.decodeStream(r)));
        if (replies.isEmpty) {
          json({'error': {'message': 'no reply queued'}}, 500);
          await res.close();
          return;
        }
        res.headers.set('content-type', 'text/event-stream; charset=utf-8');
        res.bufferOutput = false;
        for (final c in replies.removeAt(0)) {
          res.write('data: ${jsonEncode(c)}\n\n');
          await res.flush();
        }
        if (hang) return;
        if (!dropEarly) {
          res.write('data: ${jsonEncode({
            'choices': [],
            'usage': {'prompt_tokens': 1234, 'completion_tokens': 5},
          })}\n\ndata: [DONE]\n\n');
        }
      } else {
        json({'error': 'not found'}, 404);
      }
      await res.close();
    } catch (_) {
      // The client went away.
    }
  }
}
