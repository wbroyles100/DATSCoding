import 'dart:io';
import 'dart:ui' show AppExitType;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import '../app_state.dart';
import '../core/old_data.dart';
import '../core/settings.dart';
import '../core/settings_file.dart';
import '../main.dart';
import 'theme.dart';

/// Gets the data ready and then shows the app. When that does not work, it says
/// so instead of showing an app without the user's chats.
class Start extends StatefulWidget {
  const Start(this.data, {this.folder, super.key});

  /// Null when there is no place for data. Then nothing is kept.
  final OldData? data;

  /// Opened straight away.
  final String? folder;

  @override
  State<Start> createState() => _StartState();
}

class _StartState extends State<Start> {
  AppState? _app;
  String? _problem;
  bool _working = false;

  @override
  void initState() {
    super.initState();
    _go();
  }

  Future<void> _go() async {
    setState(() => _working = true);
    try {
      final app = await _prepare();
      if (!mounted) return;
      setState(() => _app = app);
      await app.refreshModels();
    } on OldDataProblem catch (e) {
      if (mounted) setState(() => _problem = e.message);
    } catch (e, stack) {
      // Whatever it is, the window must say so.
      debugPrint('The start failed: $e\n$stack');
      if (mounted && _app == null) {
        setState(() => _problem = 'The app could not start.\n\n$e');
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<AppState> _prepare() async {
    final data = widget.data;
    final notices = <String>[];
    if (data != null) {
      if (await data.bringOver()) {
        notices.add('This app is now called DATS Coding. Your chats, memory, '
            'database connections, and settings were copied from LM Studio '
            'Code. The old ones were left as they are, in ${data.old.path}. '
            'What you do here is not added there.');
      }
      final file =
          SettingsFile.open(File(p.join(data.home.path, OldData.settingsName)));
      if (file.problem case final problem?) notices.add(problem);
      SharedPreferencesStorePlatform.instance = file;
    }
    final app = AppState(Settings(await SharedPreferences.getInstance()),
        dataDir:
            data == null ? null : Directory(p.join(data.home.path, 'chats')));
    if (notices.isNotEmpty) app.notice = notices.join('\n\n');
    if (widget.folder case final folder?) await app.openFolder(folder);
    return app;
  }

  @override
  Widget build(BuildContext context) {
    if (_app case final app?) return DatsCodingApp(app);
    final problem = _problem;
    return MaterialApp(
      title: 'DATS Coding',
      debugShowCheckedModeBanner: false,
      theme: appTheme(Brightness.light),
      darkTheme: appTheme(Brightness.dark),
      home: Scaffold(
        body: Center(
          child: problem == null
              ? const Text('Getting your data ready…')
              : SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 560),
                    child: Column(spacing: 16, children: [
                      const Text('Your data is not here yet',
                          style: TextStyle(fontSize: 22)),
                      SelectableText(problem),
                      const Text('Nothing was lost or changed.'),
                      Wrap(spacing: 8, children: [
                        TextButton(
                            onPressed: () => ServicesBinding.instance
                                .exitApplication(AppExitType.required),
                            child: const Text('Close')),
                        FilledButton(
                            onPressed: _working ? null : _go,
                            child: Text(_working ? 'Working…' : 'Try again')),
                      ]),
                    ]),
                  ),
                ),
        ),
      ),
    );
  }
}
