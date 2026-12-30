import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'app_state.dart';
import 'core/old_data.dart';
import 'ui/about_dialog.dart';
import 'ui/home.dart';
import 'ui/start.dart';
import 'ui/theme.dart';

void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  registerNotices();
  final env = Platform.environment;
  final base = Platform.isWindows
      ? env['APPDATA']
      : (env['HOME'] == null ? null : p.join(env['HOME']!, '.local', 'share'));
  runApp(Start(base == null ? null : OldData(Directory(base)),
      folder: args.firstOrNull));
}

class DatsCodingApp extends StatelessWidget {
  const DatsCodingApp(this.state, {super.key});
  final AppState state;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: state.settings,
        builder: (context, _) => MaterialApp(
          title: 'DATS Coding',
          debugShowCheckedModeBanner: false,
          theme: appTheme(Brightness.light),
          darkTheme: appTheme(Brightness.dark),
          themeMode: state.settings.dark ? ThemeMode.dark : ThemeMode.light,
          home: Home(state),
        ),
      );
}
