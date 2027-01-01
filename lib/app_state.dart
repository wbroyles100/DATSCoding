import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'core/agent.dart';
import 'core/chat_file.dart';
import 'core/claude_chat.dart';
import 'core/claude_program.dart';
import 'core/db/database.dart';
import 'core/explorer.dart';
import 'core/git_ignore.dart';
import 'core/images.dart';
import 'core/lm_client.dart';
import 'core/memory.dart';
import 'core/settings.dart';
import 'core/version.dart';
import 'core/workspace.dart';

/// The file in the project that a chat was saved in or opened from: its path,
/// and what it was like then.
typedef ChatLink = ({String path, String mark});

enum Link { checking, online, offline }

/// A file open in the editor.
class OpenFile {
  OpenFile(this.path, this.disk) : text = disk.text;

  /// A picture, which is only shown.
  OpenFile.image(this.path, File file)
      : disk = TextFile(''),
        text = '' {
    _readImage(file);
  }
  final String path;

  /// The picture, if this is one.
  Uint8List? image;
  (DateTime, int)? _seen;

  void _readImage(File file) {
    final s = file.statSync();
    if (s.type != FileSystemEntityType.file) {
      throw ToolError('No file at "$path".');
    }
    if (_seen == (s.modified, s.size)) return;
    if (s.size > maxImageBytes) {
      throw ToolError('"$path" is larger than 40 MB, so it cannot be opened.');
    }
    image = file.readAsBytesSync();
    _seen = (s.modified, s.size);
  }

  /// What was on disk when it was last read or saved.
  TextFile disk;
  String text;
  bool get dirty => text != disk.text;

  /// Goes up when [text] was replaced from disk, so that the editor shows it.
  int reloads = 0;

  void _reload(TextFile now) {
    disk = now;
    text = now.text;
    reloads++;
  }
}

class AppState extends ChangeNotifier {
  AppState(this.settings, {this.dataDir, this.findClaude}) {
    settings.addListener(notifyListeners);
    databases?.addListener(_databaseChosen);
  }

  final Settings settings;

  /// Shown once when the window opens.
  String? notice;

  /// Where conversations are kept. Null turns saving off.
  final Directory? dataDir;

  /// What every chat on this PC gets. It is kept beside the chats.
  late final Memory? memory = dataDir == null
      ? null
      : Memory(File(p.join(dataDir!.parent.path, 'memory.md')));

  /// The databases that chats may use. Kept beside the chats too.
  late final Databases? databases = dataDir == null
      ? null
      : Databases(File(p.join(dataDir!.parent.path, 'databases.json')));

  /// Replaces the search for Claude Code in tests.
  final ClaudeProgram? Function()? findClaude;

  /// Opens a file or folder in File Explorer. Tests replace it.
  Future<void> Function(String full) explorer = openInExplorer;

  /// Returns a message when that is not possible.
  Future<String?> showInExplorer(String full) async {
    try {
      await explorer(full);
      return null;
    } on ToolError catch (e) {
      filesChanged();
      return e.message;
    }
  }

  Workspace? workspace;

  /// The open chats, in tab order, and the active one. There is always at
  /// least one while a folder is open.
  final List<ChatSession> chats = [];
  ChatSession? chat;
  final Map<ChatSession, String> _chatFiles = {};
  final Map<ChatSession, ChatLink> _links = {};

  /// Chats that finished in the background and were not looked at since.
  final Set<ChatSession> _unseen = {};
  bool finished(ChatSession c) => c != chat && _unseen.contains(c);

  /// The open files, in tab order, and the active one.
  final List<OpenFile> files = [];
  OpenFile? file;
  List<OpenFile> get unsaved => [
        for (final f in files)
          if (f.dirty) f,
      ];

  /// Goes up when files may have changed, so that the tree reads them again.
  int revision = 0;

  Link link = Link.checking;
  String? linkError;
  List<LmModel> models = [];
  bool loadingModel = false;

  LmClient get client => LmClient(settings.url, token: settings.token);

  /// The chosen model. A loaded instance can have a longer id than the model.
  LmModel? get model {
    for (final m in models) {
      if (m.id == settings.model) return m;
    }
    return null;
  }

  Future<void> refreshModels() async {
    link = Link.checking;
    notifyListeners();
    try {
      models = await client.listModels();
      link = Link.online;
      linkError = null;
      if (model == null && models.isNotEmpty) {
        await settings.set('model', models.first.id);
      }
    } on LmException catch (e) {
      models = [];
      link = Link.offline;
      linkError = e.message;
    }
    notifyListeners();
  }

  Future<String?> loadModel(LmModel m, int contextLength) async {
    loadingModel = true;
    notifyListeners();
    try {
      final id = await client.loadModel(m.id, contextLength);
      await settings.set('model', id);
      await refreshModels();
      return null;
    } on LmException catch (e) {
      return e.message;
    } finally {
      loadingModel = false;
      notifyListeners();
    }
  }

  /// Returns a message when the folder cannot be opened.
  Future<String?> openFolder(String folder) async {
    if (chats.any((c) => c.busy)) return 'Stop the current work first.';
    final Workspace ws;
    try {
      ws = Workspace(folder);
      Directory(ws.root).listSync();
    } on FileSystemException {
      return 'Cannot open $folder.';
    }
    for (final c in chats) {
      c.close();
    }
    workspace = ws;
    files.clear();
    file = null;
    _restoreChats();
    await settings.addRecent(ws.root);
    notifyListeners();
    return null;
  }

  /// Adds a folder to the project, for its files and its chats. Returns a
  /// message when that is not possible.
  String? addFolder(String folder) {
    if (chats.any((c) => c.busy)) return 'Stop the current work first.';
    try {
      workspace!.add(folder);
    } on ToolError catch (e) {
      return e.message;
    }
    _saveTabs();
    filesChanged();
    return null;
  }

  /// Takes an added folder off the list. Nothing is deleted.
  String? removeFolder(String name) {
    if (chats.any((c) => c.busy)) return 'Stop the current work first.';
    for (final f in [...files]) {
      if (f.path.startsWith('$name:/')) _remove(f);
    }
    workspace!.remove(name);
    _saveTabs();
    filesChanged();
    return null;
  }

  /// Added folders that could not be opened this time, such as one on a drive
  /// that is not connected. They stay on the list.
  List<String> _away = const [];

  File? _chatFile(String name) =>
      dataDir == null ? null : File(p.join(dataDir!.path, name));

  File? get _tabsFile => _chatFile('${_key(workspace!.root)}.tabs');

  /// Notices when [c] finishes while another tab is in front.
  @visibleForTesting
  void noteWhenDone(ChatSession c) {
    var busy = c.busy;
    c.addListener(() {
      if (busy && !c.busy && c != chat) _unseen.add(c);
      if (c.busy) _unseen.remove(c);
      busy = c.busy;
    });
  }

  ChatSession _addChat(String kind, String file) {
    final ws = workspace!;
    final ChatSession c = kind == 'claude'
        ? ClaudeChat(
            workspace: ws,
            settings: settings,
            saveFile: _chatFile(file),
            memory: memory,
            databases: databases,
            find: findClaude)
        : Agent(
            workspace: ws,
            settings: settings,
            client: () => client,
            model: () => model,
            saveFile: _chatFile(file),
            memory: memory,
            databases: databases);
    c.onFilesChanged = filesChanged;
    noteWhenDone(c);
    _chatFiles[c] = file;
    chats.add(c);
    return c;
  }

  /// The choice of a database as it was saved for this folder.
  String? _savedChoice;

  void _databaseChosen() {
    if (chat != null && databases!.choice != _savedChoice) _saveTabs();
  }

  /// Opens the tabs that were open in this folder. A folder from before there
  /// were tabs has one chat, which stays in its file and becomes the first.
  void _restoreChats() {
    chats.clear();
    _chatFiles.clear();
    _links.clear();
    _unseen.clear();
    chat = null;
    _away = const [];
    final key = _key(workspace!.root);
    var active = 0;
    String? database;
    try {
      final f = _tabsFile;
      if (f != null && f.existsSync()) {
        database = Databases.none; // If the file cannot be read.
        final j = jsonDecode(f.readAsStringSync()) as Map;
        database = j['database'] as String?;
        final away = <String>[];
        for (final a in (j['added'] as List?) ?? const []) {
          try {
            workspace!.add('$a');
          } on ToolError {
            away.add('$a');
          }
        }
        _away = away;
        final own = RegExp('^${RegExp.escape(key)}(-\\d+)?\\.json\$');
        for (final t in j['tabs'] as List) {
          final file = t['file'] as String;
          if (!own.hasMatch(file)) continue;
          final c = _addChat(t['kind'] as String, file);
          if ((t['path'], t['mark']) case (final String path, final String mark)) {
            _links[c] = (path: path, mark: mark);
          }
        }
        active = j['active'] as int;
      } else {
        _addChat('local', '$key.json');
      }
    } catch (e) {
      // The list is damaged, but the chats have files of their own.
      debugPrint('Could not read the list of chats: $e');
      chats.clear();
      _chatFiles.clear();
      for (final f in dataDir!.listSync().whereType<File>()) {
        final name = p.basename(f.path);
        if (name != '$key.json' &&
            !(name.startsWith('$key-') && name.endsWith('.json'))) {
          continue;
        }
        var kind = 'local';
        try {
          final j = jsonDecode(f.readAsStringSync());
          if (j is Map && j['kind'] == 'claude') kind = 'claude';
        } on Exception {
          continue;
        }
        _addChat(kind, name);
      }
    }
    if (chats.isEmpty) _addChat('local', _newName());
    chat = chats[active.clamp(0, chats.length - 1)];
    _savedChoice = database;
    databases?.choose(database);
  }

  String _newName() {
    var n = DateTime.now().microsecondsSinceEpoch;
    final key = _key(workspace!.root);
    while (_chatFiles.containsValue('$key-$n.json')) {
      n++;
    }
    return '$key-$n.json';
  }

  void _saveTabs() {
    final f = _tabsFile;
    if (f == null) return;
    try {
      f.parent.createSync(recursive: true);
      final tmp = File('${f.path}.tmp')
        ..writeAsStringSync(
            jsonEncode({
              'folder': workspace!.root,
              'active': chats.indexOf(chat!),
              'database': databases?.choice,
              'added': [...workspace!.added.values, ..._away],
              'tabs': [
                for (final c in chats)
                  {
                    'kind': c.kind,
                    'file': _chatFiles[c],
                    'path': ?_links[c]?.path,
                    'mark': ?_links[c]?.mark,
                  },
              ],
            }),
            flush: true);
      tmp.renameSync(f.path);
      _savedChoice = databases?.choice;
    } on FileSystemException catch (e) {
      debugPrint('Could not save the list of chats: $e');
    }
  }

  /// Opens a new tab. [kind] is "local" or "claude".
  void newChat(String kind) {
    chat = _addChat(kind, _newName());
    _saveTabs();
    notifyListeners();
  }

  void selectChat(ChatSession c) {
    if (!chats.contains(c)) return;
    chat = c;
    _unseen.remove(c);
    _saveTabs();
    notifyListeners();
  }

  // ---- Chats as files of the project ----

  /// What a file is like now, to see later whether something changed it.
  String? _mark(String path) {
    try {
      final s = File(workspace!.resolve(path)).statSync();
      return s.type == FileSystemEntityType.notFound
          ? null
          : '${s.modified.microsecondsSinceEpoch}-${s.size}';
    } on ToolError {
      return null;
    }
  }

  /// Where [c] is saved, and whether that file is still as it was then. Null
  /// when it has no file, or that is gone.
  ({String path, bool same})? savedAs(ChatSession c) {
    final link = _links[c];
    final mark = link == null ? null : _mark(link.path);
    return mark == null ? null : (path: link!.path, same: mark == link.mark);
  }

  /// A free name in the project folder.
  String chatNameFor(ChatSession c) {
    final name = chatFileName(c.title);
    final base = name.substring(0, name.length - chatExtension.length);
    var free = name;
    for (var i = 2; exists(free); i++) {
      free = '$base $i$chatExtension';
    }
    return free;
  }

  bool exists(String path) {
    try {
      return FileSystemEntity.typeSync(workspace!.resolve(path),
              followLinks: false) !=
          FileSystemEntityType.notFound;
    } on ToolError {
      return true;
    }
  }

  /// Saves [c] at [path] in the project, in place of what is there. Returns
  /// what to tell the user, and throws a [ToolError] when it did not work.
  Future<String> saveChat(ChatSession c, String path) async {
    final ws = workspace!;
    final full = ws.resolve(path, forWrite: true);
    final bytes = await chatFileBytes(c, app: await appVersion());
    // Written beside it and renamed, so that a failure leaves the old one whole.
    final tmp = File('$full.${DateTime.now().microsecondsSinceEpoch}.tmp$chatExtension');
    try {
      tmp.writeAsBytesSync(bytes, flush: true);
      tmp.renameSync(full);
    } on FileSystemException catch (e) {
      try {
        tmp.deleteSync();
      } on FileSystemException {
        // It was not made.
      }
      throw ToolError('The chat could not be saved: '
          '${e.osError?.message ?? e.message}');
    }
    final note = await keepOutOfGit(ws, full);
    if (identical(ws, workspace)) {
      final mark = _mark(path);
      if (mark != null && chats.contains(c)) {
        // Another tab may have had this file before.
        _links
          ..removeWhere((_, l) => l.path.toLowerCase() == path.toLowerCase())
          ..[c] = (path: path, mark: mark);
        _saveTabs();
      }
      filesChanged();
    }
    return ['Saved as $path.', ?note].join(' ');
  }

  final Set<String> _opening = {};

  /// Opens a saved chat in a new tab, or goes to its tab. Throws a [ToolError]
  /// that says why it cannot.
  Future<void> openChat(String path) async {
    final ws = workspace!;
    final mark = _mark(path);
    if (mark == null) throw ToolError('The file is not there any more.');
    for (final MapEntry(key: c, value: l) in _links.entries) {
      if (l.path.toLowerCase() == path.toLowerCase() && l.mark == mark) {
        return selectChat(c);
      }
    }
    if (dataDir == null) throw ToolError('The app has no place to keep chats.');
    if (!_opening.add(path)) return;
    try {
      final opened = await openChatFile(ws.resolve(path));
      if (!identical(ws, workspace)) return;
      final name = _newName();
      final own = _chatFile(name)!;
      own.parent.createSync(recursive: true);
      saveImages(own, opened.images);
      own.writeAsStringSync(jsonEncode({'folder': ws.root, ...opened.saved}),
          flush: true);
      final c = chat = _addChat(opened.kind, name);
      _links[c] = (path: path, mark: mark);
      _saveTabs();
      notifyListeners();
    } on FileSystemException catch (e) {
      throw ToolError('The chat could not be opened: '
          '${e.osError?.message ?? e.message}');
    } finally {
      _opening.remove(path);
    }
  }

  /// Stops a chat and removes it, with its saved messages.
  void closeChat(ChatSession c) {
    final i = chats.indexOf(c);
    if (i < 0) return;
    final working = c.busy;
    c.close();
    chats.removeAt(i);
    _links.remove(c);
    _unseen.remove(c);
    final file = _chatFiles.remove(c);
    if (chats.isEmpty) _addChat('local', _newName());
    if (chat == c) chat = chats[i < chats.length ? i : i - 1];
    _saveTabs();
    try {
      final f = file == null ? null : _chatFile(file);
      if (f != null) {
        if (f.existsSync()) f.deleteSync();
        final images = imagesOf(f);
        if (images.existsSync()) images.deleteSync(recursive: true);
      }
    } on FileSystemException catch (e) {
      debugPrint('Could not delete the chat: $e');
    }
    working ? filesChanged() : notifyListeners();
  }

  /// Ends every chat before the app closes, and lets them save first.
  Future<void> stopChats() async {
    for (final c in chats) {
      c.stop();
    }
    for (var i = 0; i < 40 && chats.any((c) => c.busy); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    for (final c in chats) {
      c.close();
    }
    databases?.close();
  }

  /// A stable name for a folder's saved chat (64-bit FNV-1a).
  static String _key(String root) {
    var h = BigInt.parse('cbf29ce484222325', radix: 16);
    final prime = BigInt.parse('100000001b3', radix: 16);
    final mask = (BigInt.one << 64) - BigInt.one;
    for (final c in (Platform.isWindows ? root.toLowerCase() : root).codeUnits) {
      h = ((h ^ BigInt.from(c)) * prime) & mask;
    }
    return h.toRadixString(16);
  }

  void filesChanged() {
    revision++;
    for (final f in [...files]) {
      try {
        if (f.image != null) {
          f._readImage(File(workspace!.resolve(f.path)));
          continue;
        }
        final now = workspace!.readIfExists(f.path);
        if (now?.text == f.text) {
          f.disk = now!;
        } else if (f.dirty) {
          // Unsaved edits are never replaced; saving warns about them instead.
        } else if (now == null) {
          _remove(f);
        } else {
          f._reload(now);
        }
      } on ToolError {
        if (!f.dirty) _remove(f); // No longer text that can be shown.
      } on FileSystemException {
        // In use by another program: keep what is shown.
      }
    }
    notifyListeners();
  }

  /// Opens a file in a new tab, or goes to its tab when it is already open.
  String? openFile(String path) {
    for (final f in files) {
      if (f.path == path) {
        selectFile(f);
        return null;
      }
    }
    try {
      file = isImagePath(path)
          ? OpenFile.image(path, File(workspace!.resolve(path)))
          : OpenFile(path, workspace!.readText(path));
      files.add(file!);
      notifyListeners();
      return null;
    } on ToolError catch (e) {
      return e.message;
    } on FileSystemException catch (e) {
      return e.message;
    }
  }

  void selectFile(OpenFile f) {
    if (!files.contains(f)) return;
    file = f;
    notifyListeners();
  }

  /// Goes [step] tabs to the right, and round to the other end.
  void cycleFile(int step) {
    if (files.length < 2) return;
    selectFile(files[(files.indexOf(file!) + step) % files.length]);
  }

  void closeFile(OpenFile f) {
    _remove(f);
    notifyListeners();
  }

  void _remove(OpenFile f) {
    final i = files.indexOf(f);
    if (i < 0) return;
    files.removeAt(i);
    if (file == f) {
      file = files.isEmpty ? null : files[i < files.length ? i : i - 1];
    }
  }

  void editFile(OpenFile f, String text) {
    final was = f.dirty;
    f.text = text;
    if (was != f.dirty) notifyListeners();
  }

  /// True when an open file was changed on disk after it was read.
  bool diskChanged(OpenFile f) {
    try {
      return workspace!.readIfExists(f.path)?.text != f.disk.text;
    } on Exception {
      return true;
    }
  }

  String? saveFile(OpenFile f) {
    try {
      workspace!.writeText(f.path, f.text, like: f.disk);
      f.disk = TextFile(f.text, crlf: f.disk.crlf, bom: f.disk.bom);
      revision++;
      notifyListeners();
      return null;
    } on ToolError catch (e) {
      return e.message;
    } on FileSystemException catch (e) {
      return e.message;
    }
  }
}
