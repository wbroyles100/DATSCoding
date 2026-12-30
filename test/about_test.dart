import 'dart:io';

import 'package:dats_coding/app_state.dart';
import 'package:dats_coding/core/settings.dart';
import 'package:dats_coding/ui/about_dialog.dart';
import 'package:dats_coding/ui/settings_dialog.dart';
import 'package:dats_coding/ui/theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  // Text loaded in one test would never arrive in the next.
  setUp(rootBundle.clear);

  final version = RegExp(r'^version: ([\d.]+)', multiLine: true)
      .firstMatch(File('pubspec.yaml').readAsStringSync())!
      .group(1)!;

  Future<void> show(WidgetTester t, Widget w,
      {Size size = const Size(1000, 900), Brightness look = Brightness.light}) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(theme: appTheme(look), home: Scaffold(body: w)));
    await t.pumpAndSettle();
  }

  testWidgets('credits, version, website, and the license', (t) async {
    final opened = <Uri>[];
    var works = true;
    await show(t, AboutAppDialog(open: (u) async {
      opened.add(u);
      return works;
    }));
    for (final text in [
      'DATS Coding', 'Version $version',
      'Wade Broyles, Digital Asset Tracking Systems Inc.',
      'Claude, by Anthropic', 'flutter_code_editor, by Akvelon Inc.',
    ]) {
      expect(find.text(text), findsOne, reason: text);
    }
    expect(find.text('Trademarks'), findsOne);
    expect(find.text(trademarks), findsOne);
    expect(File('README.md').readAsStringSync().replaceAll(RegExp(r'\s+'), ' '), contains(trademarks));
    await t.tap(find.text('https://www.datsgps.com'));
    await t.pumpAndSettle();
    expect(opened, [Uri.parse('https://www.datsgps.com')]);
    works = false;
    await t.tap(find.text('https://www.datsgps.com'));
    await t.pump();
    expect(find.textContaining('could not be opened'), findsOne);
    await t.pumpAndSettle(const Duration(seconds: 5));

    await t.tap(find.text('MIT License'));
    await t.pumpAndSettle();
    expect(find.textContaining('Copyright (c) 2026 Wade Broyles and Digital Asset Tracking Systems Inc.'), findsOne);
    expect(find.textContaining('WITHOUT WARRANTY OF ANY KIND'), findsOne);
    await t.tap(find.text('Close').last);
    await t.pumpAndSettle();
    expect(find.text('Credits'), findsOne);
  });

  test('the newest entry in the changelog is this version', () {
    final entry = RegExp(r'^## \[([\d.]+)\] - \d{4}-\d\d-\d\d$', multiLine: true)
        .firstMatch(File('CHANGELOG.md').readAsStringSync().replaceAll('\r', ''));
    expect(entry?.group(1), version);
  });

  testWidgets('Settings opens it', (t) async {
    SharedPreferences.setMockInitialValues({});
    final state = AppState(Settings(await SharedPreferences.getInstance()));
    for (final width in [360.0, 1000.0]) {
      await show(t, SettingsDialog(state), size: Size(width, 500));
      expect(t.takeException(), isNull);
      expect(find.text('Save').hitTestable(), findsOne);
      await t.tap(find.text('About'));
      await t.pumpAndSettle();
      expect(find.text('DATS Coding'), findsOne);
      await t.tap(find.text('Close'));
      await t.pumpAndSettle();
      expect(find.text('Settings'), findsOne);
    }
  });

  testWidgets('the open source licenses', (t) async {
    await show(t, const AboutAppDialog());
    await t.tap(find.text('Open source licenses'));
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(LicensePage), findsOne);
    expect(find.text(version), findsOne);
  });

  testWidgets('the notices are added to the licenses', (t) async {
    LicenseRegistry.reset();
    registerNotices();
    final all = (await t.runAsync(() => LicenseRegistry.licenses.toList()))!;
    expect([for (final l in all) l.packages.single], [
      startsWith('autotrie'), startsWith('highlight.js'),
      startsWith('Material Icons'), startsWith('Microsoft Visual C++'),
    ]);
    expect(all[1].paragraphs.map((p) => p.text).join(), contains('Ivan Sagalaev'));
  });

  for (final look in Brightness.values) {
    testWidgets('fits a small window, ${look.name}', (t) async {
      for (final size in const [Size(700, 500), Size(360, 400)]) {
        await show(t, const AboutAppDialog(), size: size, look: look);
        expect(t.takeException(), isNull);
        await t.ensureVisible(find.text('Open source licenses'));
        expect(find.text('Close'), findsOne);
      }
    });
  }
}
