import 'package:flutter/services.dart';

/// pubspec.yaml is the only place that has the version.
Future<String> appVersion() async =>
    RegExp(r'^version:\s*([^\s+]+)', multiLine: true)
        .firstMatch(await rootBundle.loadString('pubspec.yaml'))
        ?.group(1) ??
    '';
