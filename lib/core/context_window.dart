import 'dart:convert';

import 'tools.dart';

typedef Message = Map<String, dynamic>;

/// Rough and on the high side: code is about 3 characters per token.
int estimateTokens(Object? json) => (jsonEncode(json).length / 3).ceil();

Message _shortenTool(Message m, int keep) {
  final c = m['content'] as String;
  if (c.length <= keep) return m;
  return {...m, 'content': '${c.substring(0, keep)}\n$omittedMarker'};
}

Message _shortenCalls(Message m) {
  final calls = m['tool_calls'];
  if (calls is! List) return m;
  return {
    ...m,
    'tool_calls': [
      for (final c in calls)
        if ((c['function']['arguments'] as String).length <= 600)
          c
        else
          {...c as Map, 'function': _shortenFunction(c['function'] as Map)},
    ],
  };
}

Map<String, dynamic> _shortenFunction(Map f) {
  Map<String, dynamic> args;
  try {
    args = jsonDecode(f['arguments'] as String) as Map<String, dynamic>;
  } catch (_) {
    args = {};
  }
  return {
    'name': f['name'],
    'arguments': jsonEncode({
      for (final e in args.entries)
        e.key: e.value is String && (e.value as String).length > 300
            ? omittedMarker
            : e.value,
    }),
  };
}

/// Returns a copy of [history] that fits in [budget] tokens. Long tool output
/// goes first, then whole old turns. A tool result is never left without the
/// call it answers, because servers reject that.
List<Message> fitHistory(List<Message> history, int budget) {
  var out = [...history];
  bool fits() => estimateTokens(out) <= budget;
  if (fits()) return out;

  const recent = 6;
  for (var i = 0; i < out.length - recent; i++) {
    if (out[i]['role'] == 'tool') out[i] = _shortenTool(out[i], 300);
    if (out[i]['role'] == 'assistant') out[i] = _shortenCalls(out[i]);
    if (fits()) return out;
  }
  while (true) {
    final next = out.indexWhere((m) => m['role'] == 'user', 1);
    if (next < 0) break;
    out = out.sublist(next);
    if (fits()) return out;
  }
  // One long turn is left: drop its oldest steps but keep the request.
  while (true) {
    final next = out.indexWhere((m) => m['role'] == 'assistant', 2);
    if (next < 0) break;
    out = [out.first, ...out.sublist(next)];
    if (fits()) return out;
  }
  for (final keep in [6000, 2000, 500]) {
    out = [
      for (final m in out) m['role'] == 'tool' ? _shortenTool(m, keep) : m,
    ];
    if (fits()) return out;
  }
  return [for (final m in out) _shortenCalls(m)];
}
