import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../core/build_commands.dart';
import '../core/settings.dart';
import 'about_dialog.dart';
import 'common.dart';

class SettingsDialog extends StatefulWidget {
  const SettingsDialog(this.state, {super.key});
  final AppState state;
  @override
  State<SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<SettingsDialog> {
  late final Settings s = widget.state.settings;
  late final _url = TextEditingController(text: s.url);
  late final _token = TextEditingController(text: s.token);
  late final _temp =
      TextEditingController(text: s.temperature?.toString() ?? '');
  late final _claude = TextEditingController(text: s.claudePath);
  late final _builds = TextEditingController(text: s.buildCommands.join('\n'));
  late final _minutes = TextEditingController(text: '${s.buildMinutes}');
  String? _minutesError;
  final _buildsKey = GlobalKey();
  String? _buildsError;
  late String _reasoning = s.reasoning;
  late bool _dark = s.dark;
  String? _tempError;

  @override
  void dispose() {
    _url.dispose();
    _token.dispose();
    _temp.dispose();
    _claude.dispose();
    _builds.dispose();
    _minutes.dispose();
    super.dispose();
  }

  List<String> get _buildLines => [
        for (final l in _builds.text.split('\n'))
          if (l.trim().isNotEmpty) l.trim(),
      ];

  void _checkBuilds() => setState(() =>
      _buildsError = _buildLines.map(checkBuildLine).nonNulls.firstOrNull);

  Future<void> _save() async {
    _checkBuilds();
    if (_buildsError != null) {
      await Scrollable.ensureVisible(_buildsKey.currentContext!);
      return;
    }
    final t = _temp.text.trim().replaceAll(',', '.');
    final temp = double.tryParse(t);
    if (t.isNotEmpty && (temp == null || temp < 0 || temp > 2)) {
      setState(() => _tempError = 'Enter a number from 0 to 2');
      return;
    }
    final minutes = int.tryParse(_minutes.text.trim());
    if (minutes == null || minutes < 5 || minutes > 600) {
      setState(() => _minutesError = 'Enter a number from 5 to 600');
      return;
    }
    await s.set('url', _url.text.trim());
    await s.set('token', _token.text.trim());
    await s.set('temperature', temp);
    await s.set('reasoning', _reasoning);
    final claude = _claude.text.trim();
    await s.set('claudePath', claude.isEmpty ? null : claude);
    final builds = _buildLines;
    // Null keeps following the defaults.
    await s.setBuildCommands(
        listEquals(builds, defaultBuildCommands) ? null : builds);
    await s.set('buildMinutes', minutes == 30 ? null : minutes);
    await s.set('dark', _dark);
    if (mounted) Navigator.pop(context);
    await widget.state.refreshModels();
  }

  @override
  Widget build(BuildContext context) {
    final options = {
      '',
      ...?widget.state.model?.reasoningOptions,
      _reasoning,
    };
    return AlertDialog(
      title: Row(children: [
        const Expanded(child: Text('Settings')),
        TextButton(
            onPressed: () => showDialog<void>(
                context: context, builder: (_) => const AboutAppDialog()),
            child: const Text('About')),
      ]),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, spacing: 14, children: [
            const SizedBox(height: 2),
            TextField(
                controller: _url,
                decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    labelText: 'LM Studio address',
                    hintText: Settings.defaultUrl)),
            TextField(
                controller: _token,
                obscureText: true,
                decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    labelText: 'API token',
                    helperMaxLines: 2,
                    helperText: 'Only if LM Studio asks for one. It is saved '
                        'unencrypted in your user profile.')),
            DropdownButtonFormField<String>(
              isExpanded: true,
              initialValue: _reasoning,
              decoration: const InputDecoration(
                  border: OutlineInputBorder(), labelText: 'Thinking effort'),
              items: [
                for (final o in options)
                  DropdownMenuItem(
                      value: o, child: Text(o.isEmpty ? 'Model default' : o)),
              ],
              onChanged: (v) => _reasoning = v ?? '',
            ),
            TextField(
                controller: _temp,
                decoration: InputDecoration(
                    border: const OutlineInputBorder(),
                    labelText: 'Temperature',
                    hintText: 'Model default',
                    errorText: _tempError)),
            TextField(
                controller: _claude,
                decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    labelText: 'Claude Code program',
                    hintText: 'Found automatically',
                    helperMaxLines: 2,
                    helperText: 'Only if Claude chats cannot find it: the full '
                        'path of claude.exe.')),
            Column(
                key: _buildsKey,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  TextField(
                      controller: _builds,
                      minLines: 5,
                      maxLines: 8,
                      style: mono,
                      onChanged: (_) => _checkBuilds(),
                      decoration: InputDecoration(
                          border: const OutlineInputBorder(),
                          labelText:
                              'Build commands that may run without asking',
                          errorText: _buildsError,
                          errorMaxLines: 3,
                          helperMaxLines: 8,
                          helperText: 'One per line. Options may follow, but '
                              'anything combined with another command, or that '
                              'reaches outside the open folder, still asks. '
                              'Lines starting with = match only that exact '
                              'command.\n'
                              'Builds and tests run code from the project. '
                              'With both switches on, a model can write code '
                              'and run it without you seeing it first.')),
                  TextButton(
                      onPressed: () {
                        _builds.text = defaultBuildCommands.join('\n');
                        _checkBuilds();
                      },
                      child: const Text('Reset to defaults')),
                ]),
            TextField(
                controller: _minutes,
                decoration: InputDecoration(
                    border: const OutlineInputBorder(),
                    labelText: 'Time limit for builds, in minutes',
                    errorText: _minutesError,
                    helperMaxLines: 2,
                    helperText: 'Local model chats only. Other commands are '
                        'stopped after 5 minutes.')),
            SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Dark theme'),
                value: _dark,
                onChanged: (v) => setState(() => _dark = v)),
          ]),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel')),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
