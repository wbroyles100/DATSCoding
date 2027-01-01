import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'chat.dart';
import 'images.dart';
import 'workspace.dart';

/// A chat saved as a file of the project, to look at, keep, or carry on with.
///
/// It is JSON in UTF-8:
/// - `format`: always "dats-coding-chat"; `version`: 1; `app`: the version of
///   the app; `saved`: when, in UTC
/// - `kind`: "local" or "claude"; `title`; `model`: only to be read
/// - local: `messages`, as in the OpenAI chat API, but the pictures of a message
///   are names under `images`
/// - claude: `items`, what the chat shows, each with a `type`: "user", "claude",
///   "tool", or "notice"; `session` and `at`: the conversation that Claude Code
///   keeps on the PC, and the last message of it that is in the file
/// - `images`: the pictures in base64, by name
///
/// Whoever opens one may have it from someone else, so [openChatFile] takes only
/// what it knows, and nothing that would allow anything.
const chatFileFormat = 'dats-coding-chat';
const chatFileVersion = 1;
const chatExtension = '.chat';
const _maxBytes = 100 * 1024 * 1024;
const _maxEntries = 20000, _maxText = 200000;

bool isChatPath(String path) => path.toLowerCase().endsWith(chatExtension);

final _uuid = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
    caseSensitive: false);

/// An id of Claude Code, or null when it is anything else.
String? sessionIdOf(Object? id) =>
    id is String && _uuid.hasMatch(id) ? id.toLowerCase() : null;

/// Puts short paths in place of full ones in the project, wherever they are.
Object? shortPaths(Object? value, Workspace ws) {
  final places = [
    for (final MapEntry(:key, value: at) in ws.added.entries) (at, '$key:/'),
    (ws.root, ''),
  ];
  // The drive can also be written as Git Bash does: /c/Projects.
  String pattern(String at) {
    final parts = p.split(at);
    final drive = RegExp(r'^([a-zA-Z]):[\\/]*$').firstMatch(parts.first);
    return [
      drive == null
          ? RegExp.escape(parts.first.replaceAll(RegExp(r'[\\/]+$'), ''))
          : '(?<!\\w)(?:${drive[1]}:|/${drive[1]})',
      ...parts.skip(1).map(RegExp.escape),
    ].join(r'[\\/]+');
  }

  final all = [
    for (final (at, short) in places)
      (
        RegExp(
            '${pattern(at)}'
            r'(?:([\\/]+)(?=[^\s\\/"])|[\\/]*(?![\w.\\/-]))',
            caseSensitive: !Platform.isWindows),
        short
      ),
  ];
  Object? walk(Object? v) => switch (v) {
        String() => all.fold<String>(
            v,
            (s, a) => s.replaceAllMapped(
                a.$1, (m) => m[1] != null ? a.$2 : (a.$2.isEmpty ? '.' : a.$2))),
        List() => [for (final x in v) walk(x)],
        Map() => {
            for (final MapEntry(:key, :value) in v.entries)
              // JSON inside a text: it must stay whole.
              key: key == 'arguments' && value is String
                  ? jsonEncode(walk(_decoded(value)))
                  : walk(value),
          },
        _ => v,
      };
  return walk(value);
}

Object? _decoded(String json) {
  try {
    return jsonDecode(json);
  } on FormatException {
    return const <String, dynamic>{};
  }
}

/// The contents of the file for [chat].
Future<Uint8List> chatFileBytes(ChatSession chat, {required String app}) async {
  final images = {
    for (final i in chat.items)
      if (i is UserItem)
        for (final image in i.images) image.name: image.bytes,
  };
  final body = {
    'format': chatFileFormat,
    'version': chatFileVersion,
    'app': app,
    'saved': DateTime.now().toUtc().toIso8601String(),
    'kind': chat.kind,
    ...(shortPaths({'title': chat.title, ...chat.export()}, chat.workspace)
            as Map)
        .cast<String, dynamic>(),
  };
  final bytes = await _encode(body, images);
  if (bytes.length > _maxBytes) {
    throw ToolError('This chat is larger than 100 MB, so it cannot be saved as '
        'a file.');
  }
  return bytes;
}

Future<Uint8List> _encode(
        Map<String, dynamic> body, Map<String, Uint8List> images) =>
    Isolate.run(() => utf8.encode(const JsonEncoder.withIndent(' ').convert({
          ...body,
          'images': {
            for (final MapEntry(:key, :value) in images.entries)
              key: base64Encode(value),
          },
        })));

/// What was read from a file, in the form in which chats are kept in the app.
class OpenedChat {
  OpenedChat(this.kind, this.saved, this.images);
  final String kind;
  final Map<String, dynamic> saved;
  final List<ChatImage> images;
}

/// Reads the chat at [full]. Throws a [ToolError] that says what is wrong.
Future<OpenedChat> openChatFile(String full) async {
  final file = File(full);
  if (!file.existsSync()) throw ToolError('The file is not there any more.');
  if (file.lengthSync() > _maxBytes) {
    throw ToolError('The file is larger than 100 MB.');
  }
  final (String kind, Map<String, dynamic> saved, Map<String, Uint8List> raw) =
      await _parse(full);
  final images = <String, ChatImage>{};
  for (final MapEntry(:key, :value) in raw.entries) {
    try {
      // The same checks as for a picture that is added, and a new name.
      images[key] = await prepareImage(value);
    } on ToolError {
      continue;
    }
  }
  for (final m in saved[kind == 'local' ? 'messages' : 'items'] as List) {
    final names = (m as Map)['images'];
    if (names is List) {
      m['images'] = [for (final n in names) ?images[n]?.name];
      if ((m['images'] as List).isEmpty) m.remove('images');
    }
  }
  return OpenedChat(kind, saved, [...images.values]);
}

Future<(String, Map<String, dynamic>, Map<String, Uint8List>)> _parse(
        String full) =>
    Isolate.run(() {
      final Object? j;
      try {
        j = jsonDecode(utf8.decode(File(full).readAsBytesSync()));
      } on FormatException {
        throw ToolError('The file is damaged, or not a chat.');
      } on FileSystemException {
        throw ToolError('The file cannot be read.');
      }
      if (j is! Map || j['format'] != chatFileFormat || j['version'] is! int) {
        throw ToolError('The file is not a chat of DATS Coding.');
      }
      if (j['version'] as int > chatFileVersion) {
        throw ToolError('The file was made by a newer version of DATS Coding.');
      }
      final kind = j['kind'];
      final list = j[kind == 'local' ? 'messages' : 'items'];
      if ((kind != 'local' && kind != 'claude') || list is! List) {
        throw ToolError('The file is damaged.');
      }
      if (list.length > _maxEntries) {
        throw ToolError('The chat in the file is too long.');
      }
      final images = <String, Uint8List>{};
      if (j['images'] case final Map all) {
        for (final MapEntry(:key, :value) in all.entries) {
          if (images.length >= 500 ||
              key is! String ||
              value is! String ||
              value.length > maxImageBytes * 4 ~/ 3 + 4) {
            continue;
          }
          try {
            images[key] = base64Decode(value);
          } on FormatException {
            continue;
          }
        }
      }
      // The second one shows that the file knows this very conversation.
      final session = sessionIdOf(j['session']), at = sessionIdOf(j['at']);
      final saved = kind == 'local'
          ? {'messages': _messages(list)}
          : {
              'kind': 'claude',
              'opened': true,
              if (session != null && at != null) ...{
                'session': session,
                'at': at,
              },
              'items': _items(list),
            };
      if ((saved.values.last as List).isEmpty) {
        throw ToolError('There is no chat in the file.');
      }
      return (kind as String, saved, images);
    });

String _text(Object? s) {
  if (s is! String) return '';
  return s.length > _maxText ? '${s.substring(0, _maxText)}…' : s;
}

List<String>? _names(Object? images) => images is List && images.isNotEmpty
    ? [
        for (final i in images.take(ChatImage.maxPerMessage))
          if (i is String) i,
      ]
    : null;

List<Map<String, dynamic>> _items(List<dynamic> list) => [
      for (final i in list)
        if (i is Map)
          ?switch (i['type']) {
            'user' => {
                'type': 'user',
                'text': _text(i['text']),
                'images': ?_names(i['images']),
              },
            'claude' => {
                'type': 'claude',
                'text': _text(i['text']),
                'thinking': _text(i['thinking']),
              },
            'notice' => {
                'type': 'notice',
                'text': _text(i['text']),
                'error': i['error'] == true,
              },
            'tool' => {
                'type': 'tool',
                'name': _text(i['name']),
                'title': _text(i['title'] ?? i['name']),
                // Never one that waits for an answer.
                'status': const {'done', 'declined'}.contains(i['status'])
                    ? i['status']
                    : 'failed',
                'result': _text(i['result']),
              },
            _ => null,
          },
    ];

/// Only whole steps: every call of a tool with its results, in order, because
/// servers refuse anything else. No instructions from a "system".
List<Map<String, dynamic>> _messages(List<dynamic> list) {
  final out = <Map<String, dynamic>>[];
  for (var i = 0; i < list.length; i++) {
    final m = list[i];
    if (m is! Map) continue;
    if (m['role'] == 'user') {
      out.add({
        'role': 'user',
        'content': _text(m['content']),
        'images': ?_names(m['images']),
      });
    }
    if (m['role'] != 'assistant') continue;
    final calls = <Map<String, dynamic>>[];
    for (final c in m['tool_calls'] is List ? m['tool_calls'] as List : const []) {
      final fn = c is Map ? c['function'] : null;
      final args = fn is Map ? fn['arguments'] : null;
      if (fn is! Map || fn['name'] is! String || args is! String) continue;
      try {
        if (jsonDecode(args) is! Map) continue;
      } on FormatException {
        continue;
      }
      calls.add({
        'id': '${(c as Map)['id']}',
        'type': 'function',
        'function': {'name': _text(fn['name']), 'arguments': args},
      });
    }
    final results = <String, String>{};
    while (i + 1 < list.length && list[i + 1] is Map && list[i + 1]['role'] == 'tool') {
      final r = list[++i] as Map;
      results['${r['tool_call_id']}'] = _text(r['content']);
    }
    calls.removeWhere((c) => !results.containsKey(c['id']));
    final text = _text(m['content']);
    if (text.isEmpty && calls.isEmpty) continue;
    out.add({
      'role': 'assistant',
      'content': text,
      if (calls.isNotEmpty) 'tool_calls': calls,
    });
    for (final c in calls) {
      out.add({
        'role': 'tool',
        'tool_call_id': c['id'],
        'content': results[c['id']],
      });
    }
  }
  final first = out.indexWhere((m) => m['role'] == 'user');
  return first < 0 ? [] : out.sublist(first);
}

/// A name for the file of a chat with this title.
String chatFileName(String title) {
  var name = title
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(RegExp(r'^[ .]+|[ .…]+$'), '');
  if (name.isEmpty || Workspace.nameProblem(name) != null) name = 'Chat';
  return '$name$chatExtension';
}

/// The chat as plain text, for a Claude that has not seen it. The newest part
/// counts most, so the beginning is what gets left out.
String chatAsText(List<ChatItem> items, {int limit = 100000}) {
  final parts = <String>[];
  var length = 0;
  for (final i in items.reversed) {
    final text = switch (i) {
      UserItem() => 'User: ${[
          if (i.images.isNotEmpty) '[${i.images.length} image(s), not included]',
          i.text,
        ].join(' ')}',
      AssistantItem() when i.text.isNotEmpty => 'Claude: ${i.text}',
      ToolItem() => '[Step: ${i.title ?? i.name}, ${i.status.name}'
          '${i.result.isEmpty ? '' : '. Result: ${i.result.length > 1500 ? '${i.result.substring(0, 1500)}…' : i.result}'}]',
      _ => null,
    };
    if (text == null) continue;
    length += text.length;
    if (length > limit) {
      parts.add('[The beginning is left out.]');
      break;
    }
    parts.add(text);
  }
  return parts.reversed.join('\n\n');
}
