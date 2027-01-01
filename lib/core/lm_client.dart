import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// A model known to the LM Studio server.
class LmModel {
  LmModel({
    required this.id,
    String? name,
    this.loaded = false,
    this.contextLength,
    this.maxContextLength,
    this.reasoningOptions = const [],
    this.vision = false,
  }) : name = name ?? id;

  /// The id to send in chat requests.
  final String id;
  final String name;
  final bool loaded;

  /// Context length of the loaded instance. Null when unknown or not loaded.
  final int? contextLength;
  final int? maxContextLength;

  final List<String> reasoningOptions;

  /// Whether it can look at pictures, as far as the server says.
  final bool vision;
}

class LmException implements Exception {
  LmException(this.message);
  final String message;
  @override
  String toString() => message;
}

class ToolCall {
  ToolCall(this.id, this.name, this.arguments);
  String id;
  String name;

  /// Raw JSON text, exactly as the model wrote it.
  String arguments;

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': 'function',
        'function': {'name': name, 'arguments': arguments},
      };
}

class ChatResult {
  String content = '';
  String reasoning = '';
  List<ToolCall> toolCalls = [];
  String? finishReason;
  int? promptTokens;
  int? completionTokens;
}

/// Talks to LM Studio's local server.
///
/// Models come from the native `/api/v1` API (LM Studio 0.4 or newer), with
/// `/v1/models` as the fallback. Chat uses the OpenAI-compatible endpoint.
class LmClient {
  LmClient(String baseUrl, {this.token = ''}) : root = normalize(baseUrl);

  final String root;
  final String token;

  /// Accepts "host:1234", "http://host:1234/" or "http://host:1234/v1".
  static String normalize(String url) {
    var u = url.trim();
    if (u.isEmpty) u = 'http://127.0.0.1:1234';
    if (!u.contains('://')) u = 'http://$u';
    u = u.replaceAll(RegExp(r'/+$'), '');
    u = u.replaceAll(RegExp(r'/(api/)?v\d+$'), '');
    return u;
  }

  /// Goes straight to the server: a system proxy must not see this traffic.
  http.Client _http() => IOClient(HttpClient()
    ..connectionTimeout = const Duration(seconds: 6)
    ..findProxy = (_) => 'DIRECT');

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        if (token.isNotEmpty) 'Authorization': 'Bearer $token',
      };

  LmException _unreachable(Object e) => LmException(
      'Cannot reach LM Studio at $root. Check that its local server is '
      'running (Developer page in LM Studio).\n$e');

  static String _errorText(int status, String body) {
    String? detail;
    try {
      final j = jsonDecode(body);
      final e = j is Map ? j['error'] : null;
      detail = e is Map ? e['message']?.toString() : e?.toString();
    } catch (_) {}
    detail ??= body.length > 500 ? body.substring(0, 500) : body;
    if (status == 401 || status == 403) {
      return 'LM Studio refused the request ($status). It may need an API '
          'token, which you can add in Settings.\n$detail';
    }
    return 'LM Studio returned an error ($status): $detail';
  }

  Future<List<LmModel>> listModels() async {
    final client = _http();
    try {
      final http.Response r;
      try {
        r = await client
            .get(Uri.parse('$root/api/v1/models'), headers: _headers)
            .timeout(const Duration(seconds: 15));
      } catch (e) {
        throw _unreachable(e);
      }
      if (r.statusCode == 401 || r.statusCode == 403) {
        throw LmException(_errorText(r.statusCode, utf8.decode(r.bodyBytes)));
      }
      if (r.statusCode == 200) {
        final native = _parseNative(utf8.decode(r.bodyBytes));
        if (native != null) return native;
      }
      final f = await client
          .get(Uri.parse('$root/v1/models'), headers: _headers)
          .timeout(const Duration(seconds: 15));
      final body = utf8.decode(f.bodyBytes);
      if (f.statusCode != 200) throw LmException(_errorText(f.statusCode, body));
      final data = (jsonDecode(body) as Map)['data'] as List;
      return [
        for (final m in data)
          if (!m['id'].toString().contains('embed'))
            LmModel(id: m['id'].toString()),
      ];
    } on LmException {
      rethrow;
    } catch (e) {
      throw LmException('Could not read the model list from $root.\n$e');
    } finally {
      client.close();
    }
  }

  static List<LmModel>? _parseNative(String body) {
    final j = jsonDecode(body);
    if (j is! Map || j['models'] is! List) return null;
    final out = <LmModel>[];
    for (final m in j['models'] as List) {
      if (m is! Map || m['type'] != 'llm') continue;
      final caps = m['capabilities'];
      final reasoning = caps is Map ? caps['reasoning'] : null;
      final options = reasoning is Map ? reasoning['allowed_options'] : null;
      final instances = (m['loaded_instances'] as List?) ?? const [];
      LmModel make(String id, {bool loaded = false, int? context}) => LmModel(
            id: id,
            name: id == m['key'] ? m['display_name']?.toString() : id,
            loaded: loaded,
            contextLength: context,
            maxContextLength: (m['max_context_length'] as num?)?.toInt(),
            vision: caps is Map && caps['vision'] == true,
            reasoningOptions: [
              if (options is List)
                for (final o in options) o.toString(),
            ],
          );
      if (instances.isEmpty) out.add(make(m['key'].toString()));
      for (final i in instances) {
        final config = i['config'];
        out.add(make(
          i['id'].toString(),
          loaded: true,
          context: config is Map
              ? (config['context_length'] as num?)?.toInt()
              : null,
        ));
      }
    }
    out.sort((a, b) => a.loaded == b.loaded
        ? a.name.toLowerCase().compareTo(b.name.toLowerCase())
        : (a.loaded ? -1 : 1));
    return out;
  }

  /// Loads a model with a chosen context length. Returns the instance id.
  Future<String> loadModel(String key, int contextLength) async {
    final client = _http();
    try {
      final http.Response r;
      try {
        r = await client.post(Uri.parse('$root/api/v1/models/load'),
            headers: _headers,
            body: jsonEncode({'model': key, 'context_length': contextLength}));
      } catch (e) {
        throw _unreachable(e);
      }
      final body = utf8.decode(r.bodyBytes);
      if (r.statusCode != 200) throw LmException(_errorText(r.statusCode, body));
      return (jsonDecode(body) as Map)['instance_id']?.toString() ?? key;
    } finally {
      client.close();
    }
  }

  /// Whether something still takes connections there.
  Future<bool> _answers() async {
    final u = Uri.parse(root);
    try {
      (await Socket.connect(u.host, u.port,
              timeout: const Duration(seconds: 5)))
          .destroy();
      return true;
    } on SocketException {
      return false;
    }
  }

  /// Streams one reply. [onUpdate] runs after every chunk with the reply so
  /// far. Completing [cancel] stops the request, and the partial reply is
  /// returned with `finishReason` set to "cancelled".
  ///
  /// The server says nothing while it reads a long prompt. When nothing has come
  /// for [watch], this looks whether it is still there, and says so with
  /// [onQuiet]. It gives up when that fails three times in a row.
  Future<ChatResult> chat({
    required String model,
    required List<Map<String, dynamic>> messages,
    List<Map<String, dynamic>> tools = const [],
    double? temperature,
    String? reasoningEffort,
    required Future<void> cancel,
    void Function(ChatResult partial)? onUpdate,
    void Function(bool connected)? onQuiet,
    Duration watch = const Duration(seconds: 15),
  }) async {
    final client = _http();
    final result = ChatResult();
    var cancelled = false, lost = false, heard = true, looking = false;
    var failed = 0;
    final watcher = Timer.periodic(watch, (_) async {
      if (heard) {
        heard = false;
        failed = 0;
        return;
      }
      if (looking) return;
      looking = true;
      final there = await _answers();
      looking = false;
      if (heard || lost || cancelled) return;
      onQuiet?.call(there);
      failed = there ? 0 : failed + 1;
      if (failed < 3) return;
      lost = true;
      client.close();
    });
    unawaited(cancel.then((_) {
      cancelled = true;
      client.close();
    }));
    try {
      final req = http.Request('POST', Uri.parse('$root/v1/chat/completions'))
        ..headers.addAll(_headers)
        ..body = jsonEncode({
          'model': model,
          'messages': messages,
          'stream': true,
          'stream_options': {'include_usage': true},
          if (tools.isNotEmpty) 'tools': tools,
          'temperature': ?temperature,
          'reasoning_effort': ?reasoningEffort,
        });
      final http.StreamedResponse resp;
      try {
        resp = await client.send(req);
      } catch (e) {
        if (cancelled) return result..finishReason = 'cancelled';
        if (lost) rethrow;
        throw _unreachable(e);
      }
      if (resp.statusCode != 200) {
        throw LmException(
            _errorText(resp.statusCode, await resp.stream.bytesToString()));
      }
      final lines = resp.stream
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter());
      final calls = <int, ToolCall>{};
      var done = false;
      await for (final line in lines) {
        if (cancelled) break;
        heard = true;
        if (!line.startsWith('data:')) continue;
        final data = line.substring(5).trim();
        if (data == '[DONE]') {
          done = true;
          break;
        }
        if (data.isEmpty) continue;
        final j = jsonDecode(data) as Map;
        if (j['error'] != null) throw LmException(_errorText(200, data));
        final usage = j['usage'];
        if (usage is Map) {
          result.promptTokens = (usage['prompt_tokens'] as num?)?.toInt();
          result.completionTokens =
              (usage['completion_tokens'] as num?)?.toInt();
        }
        final choices = j['choices'];
        if (choices is! List || choices.isEmpty) continue;
        final choice = choices.first as Map;
        final delta = choice['delta'];
        if (delta is Map) {
          result.content += delta['content']?.toString() ?? '';
          result.reasoning +=
              (delta['reasoning_content'] ?? delta['reasoning'])?.toString() ??
                  '';
          for (final c in (delta['tool_calls'] as List?) ?? const []) {
            final index = (c['index'] as num?)?.toInt() ?? calls.length;
            final call = calls.putIfAbsent(index, () => ToolCall('', '', ''));
            final id = c['id']?.toString() ?? '';
            if (id.isNotEmpty) call.id = id;
            final f = c['function'];
            if (f is Map) {
              final name = f['name']?.toString() ?? '';
              if (name.isNotEmpty) call.name = name;
              call.arguments += f['arguments']?.toString() ?? '';
            }
          }
          result.toolCalls = [
            for (final i in calls.keys.toList()..sort()) calls[i]!,
          ];
        }
        if (choice['finish_reason'] != null) {
          result.finishReason = choice['finish_reason'].toString();
        }
        onUpdate?.call(result);
      }
      if (cancelled) {
        result.finishReason = 'cancelled';
      } else if (!done && result.finishReason == null) {
        throw LmException('LM Studio closed the connection before the reply '
            'was finished. The model may have run out of memory or been '
            'unloaded.');
      }
      final stamp = DateTime.now().microsecondsSinceEpoch;
      for (final (i, c) in result.toolCalls.indexed) {
        if (c.id.isEmpty) c.id = 'call_${stamp}_$i';
      }
      return result;
    } on LmException {
      rethrow;
    } catch (e) {
      if (cancelled) return result..finishReason = 'cancelled';
      throw LmException('The connection to LM Studio was lost.\n'
          '${lost ? 'Nothing answers at $root any more.' : e}');
    } finally {
      watcher.cancel();
      client.close();
    }
  }
}
