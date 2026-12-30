import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'common.dart';

/// The name in the credits here. LICENSE, README.md, Runner.rc, and launcher.rc
/// have it too.
const authorName = 'Wade Broyles, Digital Asset Tracking Systems Inc.';
const motto = 'Avoid clutter, keep it simple!';
const authorSite = 'https://www.datsgps.com';

/// README.md has it too.
const trademarks = 'DATS Coding is an independent app. Microsoft and SQL Server '
    'are trademarks of the Microsoft group of companies. Postgres and '
    'PostgreSQL are trademarks or registered trademarks of the PostgreSQL '
    'Community Association of Canada. LM Studio, Claude, Flutter and other '
    'names belong to their respective owners. DATS Coding is not affiliated '
    'with or endorsed by any of them or by Anthropic.';

/// Adds the notices that are not in the license files of the packages.
void registerNotices() => LicenseRegistry.addLicense(() async* {
      final text = (await rootBundle.loadString('THIRD_PARTY_NOTICES.txt'))
          .replaceAll('\r\n', '\n');
      for (final part in text.split('${'=' * 80}\n').skip(1)) {
        final end = part.indexOf('\n');
        yield LicenseEntryWithLineBreaks(
            [part.substring(0, end)], part.substring(end).trim());
      }
    });

/// pubspec.yaml is the only place that has the version.
Future<String> appVersion() async =>
    RegExp(r'^version:\s*([^\s+]+)', multiLine: true)
        .firstMatch(await rootBundle.loadString('pubspec.yaml'))
        ?.group(1) ??
    '';

class AboutAppDialog extends StatefulWidget {
  const AboutAppDialog({this.open = launchUrl, super.key});

  /// Opens a page in the browser. Replaced in tests.
  final Future<bool> Function(Uri) open;

  @override
  State<AboutAppDialog> createState() => _AboutAppDialogState();
}

class _AboutAppDialogState extends State<AboutAppDialog> {
  String _version = '';

  @override
  void initState() {
    super.initState();
    appVersion().then((v) {
      if (mounted) setState(() => _version = v);
    });
  }

  Future<void> _site() async {
    var opened = false;
    try {
      opened = await widget.open(Uri.parse(authorSite));
    } on PlatformException catch (_) {
      // Said below.
    }
    if (!opened && mounted) {
      showMessage(context, 'The browser could not be opened: $authorSite');
    }
  }

  Future<void> _license() async {
    final text = await rootBundle.loadString('LICENSE');
    if (!mounted) return;
    await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
                scrollable: true,
                content: SelectableText(text.trim()),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Close')),
                ]));
  }

  Widget _logo(double size) => Image.asset('assets/logo.png',
      width: size, height: size, filterQuality: FilterQuality.medium);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    Widget credit(String who, String what, {Widget? link}) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(who, style: const TextStyle(fontWeight: FontWeight.w600)),
              Text(what),
              ?link,
            ]);
    return AlertDialog(
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 14,
              children: [
                Row(spacing: 16, children: [
                  _logo(64),
                  Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('DATS Coding', style: theme.headlineSmall),
                          Text('Version $_version'),
                          const Text(motto,
                              style: TextStyle(fontStyle: FontStyle.italic)),
                        ]),
                  ),
                ]),
                const Text('Work on a code folder with an AI model: a local '
                    'one, or Claude.'),
                Text('Credits', style: theme.titleMedium),
                credit(authorName, 'Idea, direction, and testing',
                    link: TextButton(
                        style: TextButton.styleFrom(
                            padding: EdgeInsets.zero,
                            visualDensity: VisualDensity.compact),
                        onPressed: _site,
                        child: const Text(authorSite))),
                credit('Claude, by Anthropic', 'Wrote the code with Wade'),
                credit(
                    'flutter_code_editor, by Akvelon Inc.',
                    'The code editor, based on code by Bertrand Bevillard. '
                        'This app adds its own text box, line numbers, and '
                        'undo.'),
                const Text('Released under the MIT License.'),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  OutlinedButton(
                      onPressed: _license, child: const Text('MIT License')),
                  OutlinedButton(
                      onPressed: () => showLicensePage(
                          context: context,
                          applicationName: 'DATS Coding',
                          applicationVersion: _version,
                          applicationIcon: Padding(
                              padding: const EdgeInsets.all(8),
                              child: _logo(48))),
                      child: const Text('Open source licenses')),
                ]),
                Text('Trademarks', style: theme.titleMedium),
                Text(trademarks, style: theme.bodySmall),
              ]),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close')),
      ],
    );
  }
}
