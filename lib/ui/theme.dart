import 'package:material_ui/material_ui.dart';

ThemeData appTheme(Brightness b) => b == Brightness.dark
    ? ThemeData(
        colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFF2F7D6B), brightness: b),
        visualDensity: VisualDensity.compact,
      )
    : ThemeData(
        colorScheme: _light,
        visualDensity: VisualDensity.compact,
        // Text fields, the open file among them, are almost white.
        inputDecorationTheme: InputDecorationThemeData(
            filled: true,
            fillColor: _light.surfaceContainerLowest,
            hoverColor: Colors.transparent),
      );

/// Light mode: soft blue surfaces, lightest where there is text to read.
final _light = ColorScheme.fromSeed(seedColor: const Color(0xFF2F5F9E))
    .copyWith(
  primary: const Color(0xFF2C5F9E),
  onPrimary: Colors.white,
  // Selected tabs and files, and the user's messages.
  secondaryContainer: const Color(0xFFCDDFF5),
  onSecondaryContainer: const Color(0xFF12304F),
  // The bar that asks for attention stays warm, so that it stands out.
  tertiaryContainer: const Color(0xFFFFE8C4),
  onTertiaryContainer: const Color(0xFF3D2A00),
  surface: const Color(0xFFF3F7FC),
  onSurface: const Color(0xFF1A1F27),
  onSurfaceVariant: const Color(0xFF434C58),
  // Cards and text fields; menus; bars and the file list; dialogs; code.
  surfaceContainerLowest: const Color(0xFFFDFEFF),
  surfaceContainerLow: const Color(0xFFF0F5FB),
  surfaceContainer: const Color(0xFFE7EFF9),
  surfaceContainerHigh: const Color(0xFFE6EEF8),
  surfaceContainerHighest: const Color(0xFFDCE7F4),
  outline: const Color(0xFF566270),
  outlineVariant: const Color(0xFFC0CDDD),
);

/// Gives bars, the file list, and cards their own shade in light mode. In dark
/// mode they have the color of the window.
class Shade extends StatelessWidget {
  const Shade.panel({required this.child, super.key})
      : _card = false,
        borderRadius = null;
  const Shade.card({required this.child, this.borderRadius, super.key})
      : _card = true;
  final bool _card;
  final BorderRadius? borderRadius;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final light = scheme.brightness == Brightness.light;
    return Material(
      type: light ? MaterialType.canvas : MaterialType.transparency,
      color: !light
          ? null
          : _card
              ? scheme.surfaceContainerLowest
              : scheme.surfaceContainer,
      borderRadius: borderRadius,
      child: child,
    );
  }
}
