import 'dart:convert';

import 'workspace.dart';

Map<String, dynamic> toolSpec(String name, String description,
        Map<String, dynamic> properties, List<String> required) =>
    {
      'type': 'function',
      'function': {
        'name': name,
        'description': description,
        'parameters': {
          'type': 'object',
          'properties': properties,
          'required': required,
        },
      },
    };

Map<String, dynamic> toolField(String type, String description) =>
    {'type': type, 'description': description};

final List<Map<String, dynamic>> toolSpecs = [
  toolSpec('list_files', 'List files and folders in the project.', {
    'path': toolField('string', 'Folder, relative to the project. Default "."'),
    'depth': toolField('integer', 'Levels to go down, 1 to 6. Default 2.'),
  }, []),
  toolSpec('read_file', 'Read a text file. Each line starts with its number and a tab.', {
    'path': toolField('string', 'File, relative to the project.'),
    'start_line': toolField('integer', 'First line to read. Default 1.'),
    'end_line': toolField('integer', 'Last line to read. Default 400 lines on.'),
  }, ['path']),
  toolSpec('search_text', 'Find text in project files, ignoring case.', {
    'query': toolField('string', 'Text to find.'),
    'regex': toolField('boolean', 'Treat query as a regular expression.'),
    'path': toolField('string', 'Only search this file or folder.'),
  }, ['query']),
  toolSpec('edit_file',
      'Replace text in an existing file. Prefer this to write_file for changes.', {
    'path': toolField('string', 'File, relative to the project.'),
    'old_text': toolField('string',
        'Exact text to replace, without line numbers. It must occur once, so include nearby lines.'),
    'new_text': toolField('string', 'Text to put in its place.'),
    'replace_all': toolField('boolean', 'Replace every occurrence.'),
  }, ['path', 'old_text', 'new_text']),
  toolSpec('write_file', 'Create a file, or replace everything in it.', {
    'path': toolField('string', 'File, relative to the project.'),
    'content': toolField('string', 'The complete file content.'),
  }, ['path', 'content']),
];

/// [folders] is whether the project has more than one.
List<Map<String, dynamic>> commandSpecs({required bool folders}) {
  final command = {
    'command': toolField('string', 'The command.'),
    if (folders)
      'folder': toolField('string',
          'Folder to run it in, such as "api:/". Default: the main folder.'),
  };
  final id = {'id': toolField('integer', 'Number of the command.')};
  return [
    toolSpec('run_command',
        'Run a shell command in the project folder, wait until it ends, and return its output. For programs that keep running, use start_command.',
        command, ['command']),
    toolSpec('start_command',
        'Start a command that keeps running, such as a server, "flutter run", or "adb logcat". Returns its number and first output. It ends with the chat.',
        command, ['command']),
    toolSpec('read_output',
        'Get the new output of a command from start_command, and whether it still runs.', {
      ...id,
      'wait_seconds': toolField('integer', 'Wait up to this long for new output, 0 to 60. Default 5.'),
    }, ['id']),
    toolSpec('send_input',
        'Send text to a command from start_command. For "flutter run", send only the key: r reloads, R restarts, q quits. For others, a line end is added.', {
      ...id,
      'text': toolField('string', 'The text or key.'),
    }, ['id', 'text']),
    toolSpec('stop_command', 'Stop a command from start_command.', id, ['id']),
  ];
}

/// Offered only when there is a memory file.
final List<Map<String, dynamic>> memorySpecs = [
  toolSpec('save_memory',
      'Save one short fact for all later chats on this PC. Use it when the user asks to save or remember something. When the value is not known, as in "save path to adb", first find it with the other tools and save the real value. If it cannot be found, say so and save nothing. Never save passwords or keys.', {
    'text': toolField('string', 'The fact on one line, at most 500 characters.'),
  }, ['text']),
  toolSpec('edit_memory',
      'Change or remove something in the memory, when the user asks to change or forget it.', {
    'old_text': toolField('string', 'Exact text from the memory. It must occur once.'),
    'new_text': toolField('string', 'Text to put in its place. Empty removes it.'),
  }, ['old_text', 'new_text']),
];

/// Stands in for text that was left out to save context. The model must never
/// write it to a file.
const omittedMarker = '[[omitted to save context; read the file again]]';

/// A file change that is worked out but not yet written.
class FileChange {
  FileChange(this.path, this.before, this.after);
  final String path;

  /// Null when the file is new.
  final TextFile? before;
  final String after;
}

Map<String, dynamic> parseArguments(String raw) {
  if (raw.trim().isEmpty) return {};
  try {
    final j = jsonDecode(raw);
    if (j is Map<String, dynamic>) return j;
  } on FormatException {
    // Reported below.
  }
  throw ToolError('The arguments were not a valid JSON object. Try again.');
}

String stringArg(Map<String, dynamic> a, String key) {
  final v = a[key];
  if (v is! String) throw ToolError('"$key" is required and must be text.');
  return v;
}

int? intArg(Map<String, dynamic> a, String key) {
  final v = a[key];
  return v is num ? v.toInt() : (v is String ? int.tryParse(v) : null);
}

bool boolArg(Map<String, dynamic> a, String key) =>
    a[key] == true || a[key] == 'true';

FileChange planChange(Workspace ws, String tool, Map<String, dynamic> a) {
  final path = stringArg(a, 'path');
  ws.resolve(path, forWrite: true);
  final before = ws.readIfExists(path);
  final String after;
  if (tool == 'write_file') {
    after = stringArg(a, 'content').replaceAll('\r\n', '\n');
  } else {
    if (before == null) {
      throw ToolError('No file at "$path". Use write_file to create it.');
    }
    final old = stringArg(a, 'old_text').replaceAll('\r\n', '\n');
    final fresh = stringArg(a, 'new_text').replaceAll('\r\n', '\n');
    if (old.isEmpty) throw ToolError('"old_text" is empty.');
    final count = old.allMatches(before.text).length;
    if (count == 0) {
      throw ToolError('"old_text" was not found in "$path". Read the file and '
          'copy the text exactly, without line numbers.');
    }
    if (count > 1 && !boolArg(a, 'replace_all')) {
      throw ToolError('"old_text" occurs $count times in "$path". Include more '
          'nearby lines, or set replace_all.');
    }
    after = before.text.replaceAll(old, fresh);
  }
  if (after.contains(omittedMarker)) {
    throw ToolError('The text contains the placeholder for omitted content. '
        'Write the real content instead.');
  }
  if (before != null && before.text == after) {
    throw ToolError('This would not change "$path".');
  }
  return FileChange(path, before, after);
}
