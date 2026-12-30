import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:dats_coding/ui/theme.dart';
import 'package:material_ui/material_ui.dart';

double contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return (max(x, y) + 0.05) / (min(x, y) + 0.05);
}

void main() {
  test('light mode is readable on every surface', () {
    final s = appTheme(Brightness.light).colorScheme;
    const green = Color(0xFFDDF4E4), red = Color(0xFFFBE1E3);
    final surfaces = [
      s.surface, s.surfaceContainerLowest, s.surfaceContainerLow,
      s.surfaceContainer, s.surfaceContainerHigh, s.surfaceContainerHighest,
    ];
    for (final on in surfaces) {
      for (final text in [
        s.onSurface, s.onSurfaceVariant, s.outline, s.primary, s.error,
      ]) {
        expect(contrast(text, on), greaterThan(4.5), reason: '$text on $on');
      }
    }
    for (final (text, on) in [
      (s.onPrimary, s.primary),
      (s.onSurface, s.secondaryContainer),
      (s.onSecondaryContainer, s.secondaryContainer),
      (s.onSurfaceVariant, s.secondaryContainer),
      (s.onSurface, s.tertiaryContainer),
      (s.primary, s.tertiaryContainer),
      (s.onSurface, green),
      (s.onSurface, red),
    ]) {
      expect(contrast(text, on), greaterThan(4.5), reason: '$text on $on');
    }
    // Blue, but only a little.
    for (final c in surfaces) {
      expect(c.b, greaterThan(c.r));
      expect(HSVColor.fromColor(c).saturation, lessThan(0.12));
    }
  });

  test('dark mode keeps its colors', () {
    final t = appTheme(Brightness.dark);
    expect(
        t.colorScheme,
        ColorScheme.fromSeed(
            seedColor: const Color(0xFF2F7D6B), brightness: Brightness.dark));
    expect(t.inputDecorationTheme.filled, isFalse);
  });
}
