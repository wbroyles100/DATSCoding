import 'dart:convert';

import 'lm_client.dart';

final _xmlCall = RegExp(r'<tool_call>\s*<function=([\w.-]+)>\s*([\s\S]*?)'
    r'</function>\s*</tool_call>\s*');
final _parameter =
    RegExp(r'<parameter=([\w.-]+)>\n?([\s\S]*?)\n?</parameter>\s*');
final _jsonCall = RegExp(r'<tool_call>\s*(\{[\s\S]*?\})\s*</tool_call>\s*');

/// Finds tool calls that the server left in the reply as text, which LM Studio
/// sometimes does for models it does not list as trained for tool use. Reads
/// Qwen's `<function=name>` form and the older JSON form.
///
/// Only whole calls at the very end of the reply count, so that a call the
/// model merely quotes or leaves unfinished is never run. Otherwise returns
/// the text unchanged and no calls.
(String text, List<ToolCall> calls) splitTextCalls(String text) {
  final none = (text, <ToolCall>[]);
  final start = text.indexOf('<tool_call>');
  if (start < 0) return none;
  final stamp = DateTime.now().microsecondsSinceEpoch;
  final calls = <ToolCall>[];
  void add(String name, Object? args) => calls.add(
      ToolCall('text_${stamp}_${calls.length}', name, jsonEncode(args)));

  var at = start;
  while (at < text.length) {
    final xml = _xmlCall.matchAsPrefix(text, at);
    if (xml != null) {
      final body = xml[2]!;
      final args = <String, String>{};
      var pos = 0;
      while (pos < body.length) {
        final p = _parameter.matchAsPrefix(body, pos);
        if (p == null) return none;
        args[p[1]!] = p[2]!;
        pos = p.end;
      }
      add(xml[1]!, args);
      at = xml.end;
      continue;
    }
    final json = _jsonCall.matchAsPrefix(text, at);
    if (json == null) return none;
    try {
      final j = jsonDecode(json[1]!);
      if (j is! Map || j['name'] is! String || j['arguments'] is! Map) {
        return none;
      }
      add(j['name'] as String, j['arguments']);
    } on FormatException {
      return none;
    }
    at = json.end;
  }
  return (text.substring(0, start).trimRight(), calls);
}
