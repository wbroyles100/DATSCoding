import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

/// Keeps the settings in a file beside the chats. The package's own store would
/// use a place that depends on the names in the program's version information.
class SettingsFile extends InMemorySharedPreferencesStore {
  SettingsFile._(this.file, this.problem, super.data) : super.withData();

  final File file;

  /// What to tell the user when the file could not be read.
  final String? problem;

  static SettingsFile open(File file) {
    if (!file.existsSync()) return SettingsFile._(file, null, {});
    try {
      final data = jsonDecode(file.readAsStringSync()) as Map;
      return SettingsFile._(file, null, data.cast<String, Object>());
    } on Exception catch (_) {
      return _damaged(file);
    } on TypeError catch (_) {
      return _damaged(file);
    }
  }

  static SettingsFile _damaged(File file) {
    final aside = '${file.path}.damaged';
    file.copySync(aside);
    return SettingsFile._(
        file,
        'The settings could not be read, so they are back to the first ones. '
        'Your chats are still there. The damaged file was kept as $aside.',
        {});
  }

  Future<bool> _save() async {
    try {
      final all = await getAllWithParameters(
          GetAllParameters(filter: PreferencesFilter(prefix: '')));
      file.parent.createSync(recursive: true);
      File('${file.path}.tmp')
        ..writeAsStringSync(jsonEncode(all), flush: true)
        ..renameSync(file.path);
      return true;
    } on FileSystemException catch (e) {
      debugPrint('Could not save the settings: $e');
      return false;
    }
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    await super.setValue(valueType, key, value);
    return _save();
  }

  @override
  Future<bool> remove(String key) async {
    await super.remove(key);
    return _save();
  }

  @override
  Future<bool> clearWithParameters(ClearParameters parameters) async {
    await super.clearWithParameters(parameters);
    return _save();
  }
}
