import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

/// Why the data could not be brought over. Nothing is lost then.
class OldDataProblem implements Exception {
  OldDataProblem(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Brings the data over from when the app was called LM Studio Code.
///
/// Everything is copied to a folder beside the new one, compared, and only then
/// renamed to the new one. So the new folder is either complete or not there,
/// and a copy that was interrupted starts again. The old data is only read.
class OldData {
  OldData(this.appData, {this.running = oldAppRunning, this.copied});

  /// The user's folder for the data of apps.
  final Directory appData;

  /// Whether the old app is open.
  final Future<bool> Function() running;

  /// Called after each copied file, for tests.
  final void Function(String name)? copied;

  Directory get home => Directory(p.join(appData.path, 'DATS Coding'));
  Directory get old => Directory(p.join(appData.path, 'LmStudioCode'));
  File get _oldSettings => File(p.join(
      appData.path, 'dev.local', 'lmstudio_code', 'shared_preferences.json'));
  Directory get _part => Directory(p.join(appData.path, 'DATS Coding.part'));

  static const settingsName = 'settings.json';

  static bool _hasFiles(Directory d) =>
      d.existsSync() && d.listSync(recursive: true).any((e) => e is! Directory);

  /// The old files by the name that they get.
  Map<String, File> _files() => {
        if (old.existsSync())
          for (final f in old.listSync(recursive: true).whereType<File>())
            // What a write that did not finish left behind.
            if (!f.path.endsWith('.tmp')) p.relative(f.path, from: old.path): f,
        if (_oldSettings.existsSync()) settingsName: _oldSettings,
      };

  Future<void> _mustBeClosed() async {
    if (await running()) {
      throw OldDataProblem('LM Studio Code is still open. That is this app '
          'under its old name. Close it, so that your chats and settings can '
          'be copied. Then choose "Try again".');
    }
  }

  /// True when data was brought over, false when there is nothing to do.
  Future<bool> bringOver() async {
    try {
      if (_hasFiles(home) || _files().isEmpty) return false;
      await _mustBeClosed();
      final lock = await File('${_part.path}.lock').open(mode: FileMode.write);
      try {
        try {
          await lock.lock();
        } on FileSystemException {
          throw OldDataProblem('Another window is copying your data right now. '
              'Choose "Try again" in a moment.');
        }
        return await _copy();
      } finally {
        await lock.close();
        try {
          File('${_part.path}.lock').deleteSync();
        } on FileSystemException {
          // Another window has it open.
        }
      }
    } on FileSystemException catch (e) {
      throw OldDataProblem('Your chats and settings could not be copied to '
          'their new place.\n\n${e.path ?? ''}\n'
          '${e.osError?.message ?? e.message}');
    }
  }

  Future<bool> _copy() async {
    if (_hasFiles(home)) return false; // Another window was faster.
    if (_part.existsSync()) _part.deleteSync(recursive: true);
    final files = _files();
    for (final MapEntry(key: name, value: from) in files.entries) {
      final to = File(p.join(_part.path, name));
      to.parent.createSync(recursive: true);
      to.writeAsBytesSync(from.readAsBytesSync(), flush: true);
      to.setLastModifiedSync(from.lastModifiedSync());
      copied?.call(name);
    }

    // Compared with what is there now, in case it changed in the meantime.
    final now = _files();
    if (!setEquals(now.keys.toSet(), files.keys.toSet()) ||
        now.entries.any((e) => !listEquals(e.value.readAsBytesSync(),
            File(p.join(_part.path, e.key)).readAsBytesSync()))) {
      throw OldDataProblem('Your chats and settings changed while they were '
          'being copied. Choose "Try again".');
    }
    await _mustBeClosed();

    if (_hasFiles(home)) return false;
    if (home.existsSync()) home.deleteSync(recursive: true); // Empty folders.
    for (var tries = 25; ; tries--) {
      try {
        _part.renameSync(home.path);
        return true;
      } on FileSystemException {
        // Virus scanners can hold on to new files for a moment.
        if (tries == 0) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    }
  }
}

/// Whether the app with the old name is open for this user.
Future<bool> oldAppRunning() async {
  if (!Platform.isWindows) return false;
  final ProcessResult r;
  try {
    r = await Process.run(
        p.join(Platform.environment['SystemRoot'] ?? r'C:\Windows', 'System32',
            'tasklist.exe'),
        ['/FO', 'CSV', '/NH'],
        stdoutEncoding: latin1);
  } on ProcessException catch (e) {
    throw OldDataProblem('Windows did not say which apps are open: $e');
  }
  return oldAppIn('${r.stdout}', pid);
}

/// Looks for the old app in the list of [self]'s Windows session.
@visibleForTesting
bool oldAppIn(String list, int self) {
  // "name","pid","session name","session number","memory"
  final rows = [
    for (final line in const LineSplitter().convert(list))
      if (line.startsWith('"')) line.substring(1).split('","'),
  ].where((r) => r.length >= 4).toList();
  final own = rows.where((r) => r[1] == '$self').firstOrNull;
  if (own == null) {
    throw OldDataProblem('Windows did not say which apps are open.');
  }
  return rows.any((r) =>
      r[3] == own[3] &&
      const {'lmstudio_code.exe', 'lmstudiocode.exe'}
          .contains(r[0].toLowerCase()));
}
