import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'build_commands.dart';

class Settings extends ChangeNotifier {
  Settings(this._prefs);
  final SharedPreferences _prefs;

  static const defaultUrl = 'http://127.0.0.1:1234';

  String get url => _prefs.getString('url') ?? defaultUrl;
  String get token => _prefs.getString('token') ?? '';
  String get model => _prefs.getString('model') ?? 'qwen/qwen4-35b-a3b';

  /// Empty means the model's own default.
  String get reasoning => _prefs.getString('reasoning') ?? '';

  /// Null means the model's own default.
  double? get temperature => _prefs.getDouble('temperature');

  /// Used to load a model, and when the server does not report a length.
  int get contextLength => _prefs.getInt('context') ?? 32768;
  bool get autoApproveEdits => _prefs.getBool('autoEdits') ?? false;

  /// Whether the commands in [buildCommands] run without asking.
  bool get autoRunBuilds => _prefs.getBool('autoBuilds') ?? false;
  List<String> get buildCommands {
    final own = _prefs.getStringList('buildCommands');
    if (own == null) return defaultBuildCommands;
    // A list from before the later defaults gets them once. From then on it is
    // the user's own, and what they take out stays out.
    return (_prefs.getInt('buildCommandsVersion') ?? 1) >= 2
        ? own
        : {...own, ...buildCommandsSince2}.toList();
  }

  /// Null goes back to following the defaults.
  Future<void> setBuildCommands(List<String>? lines) async {
    await set('buildCommandsVersion', lines == null ? null : 2);
    await set('buildCommands', lines);
  }

  /// How many minutes a build or test may take. Other commands get 5.
  int get buildMinutes => _prefs.getInt('buildMinutes') ?? 30;

  /// Adds a line to the list, unless it is there. Returns what to tell the user.
  Future<String> addBuildCommand(String line) async {
    if (!buildCommands.contains(line)) {
      await setBuildCommands([...buildCommands, line]);
    }
    return 'Added to the command list.'
        '${autoRunBuilds ? '' : ' Turn on "Run build commands without asking" '
            'to skip this question next time.'}';
  }

  /// The editor's part of the window's width, and the file tree's width.
  double get editorShare => _prefs.getDouble('editorShare') ?? 0.4;
  double get treeWidth => _prefs.getDouble('treeWidth') ?? 240;

  /// Where Claude Code is. Empty means that the app looks for it.
  String get claudePath => _prefs.getString('claudePath') ?? '';

  /// Projects with Claude Code settings that the user trusts.
  List<String> get claudeFolders =>
      _prefs.getStringList('claudeFolders') ?? const [];
  bool get dark => _prefs.getBool('dark') ?? true;
  List<String> get recent => _prefs.getStringList('recent') ?? const [];

  Future<void> set(String key, Object? value) async {
    switch (value) {
      case null:
        await _prefs.remove(key);
      case final String v:
        await _prefs.setString(key, v);
      case final bool v:
        await _prefs.setBool(key, v);
      case final int v:
        await _prefs.setInt(key, v);
      case final double v:
        await _prefs.setDouble(key, v);
      case final List<String> v:
        await _prefs.setStringList(key, v);
      default:
        throw ArgumentError.value(value, key);
    }
    notifyListeners();
  }

  Future<void> addRecent(String folder) => set(
      'recent', [folder, ...recent.where((f) => f != folder)].take(8).toList());
}
