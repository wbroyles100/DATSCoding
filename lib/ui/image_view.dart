import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/images.dart';

/// Shows a picture: whole at first, then larger or smaller, and moved by
/// dragging.
class ImageView extends StatefulWidget {
  const ImageView(this.bytes, {super.key});
  final Uint8List bytes;

  @override
  State<ImageView> createState() => _ImageViewState();
}

class _ImageViewState extends State<ImageView> {
  Size? _size;
  String? _problem;

  /// Screen points for each point of the picture. Null fits it in the window.
  double? _zoom;
  Offset _at = Offset.zero;

  /// From the last layout.
  Size _window = Size.zero;
  double _ratio = 1;

  @override
  void initState() {
    super.initState();
    _measure();
  }

  @override
  void didUpdateWidget(ImageView old) {
    super.didUpdateWidget(old);
    if (!identical(old.bytes, widget.bytes)) _measure();
  }

  Future<void> _measure() async {
    final bytes = widget.bytes;
    Size? size;
    String? problem;
    try {
      final (w, h) = await imageSize(bytes);
      if (isHugeImage(w, h)) {
        problem = 'This image is too large to show: $w × $h pixels.';
      } else if (w > 0 && h > 0) {
        size = Size(w.toDouble(), h.toDouble());
      }
    } catch (_) {
      // Said below.
    }
    if (!mounted || !identical(bytes, widget.bytes)) return;
    setState(() {
      if (size != _size) {
        _zoom = null;
        _at = Offset.zero;
      }
      _size = size;
      _problem = size == null
          ? problem ?? 'This image is damaged or of an unknown kind.'
          : null;
    });
  }

  double get _fit {
    final s = _size!;
    return min(1, min(_window.width * _ratio / s.width,
        _window.height * _ratio / s.height));
  }

  Size _shown(double zoom) => _size! * (zoom / _ratio);

  Offset _inside(Offset at, double zoom) {
    final s = _shown(zoom);
    final x = max(0.0, (s.width - _window.width) / 2);
    final y = max(0.0, (s.height - _window.height) / 2);
    return Offset(at.dx.clamp(-x, x), at.dy.clamp(-y, y));
  }

  /// Keeps the point at [from], counted from the middle, where it is.
  void _zoomBy(double factor, [Offset from = Offset.zero]) {
    if (_size == null) return;
    final old = _zoom ?? _fit;
    final now = (old * factor).clamp(min(_fit, 0.05), 32.0).toDouble();
    setState(() {
      _at = _inside(from - (from - _at) * (now / old), now);
      _zoom = now;
    });
  }

  void _move(Offset by) =>
      setState(() => _at = _inside(_at + by, _zoom ?? _fit));

  void _wheel(PointerSignalEvent e) {
    if (e is! PointerScrollEvent || _size == null) return;
    GestureBinding.instance.pointerSignalResolver.register(e, (_) {
      if (HardwareKeyboard.instance.isControlPressed) {
        _zoomBy(e.scrollDelta.dy > 0 ? 1 / 1.2 : 1.2,
            e.localPosition - _window.center(Offset.zero));
      } else {
        _move(-e.scrollDelta);
      }
    });
  }

  static String _bytes(int n) => n < 1024
      ? '$n bytes'
      : n < 1024 * 1024
          ? '${(n / 1024).toStringAsFixed(n < 10240 ? 1 : 0)} KB'
          : '${(n / 1024 / 1024).toStringAsFixed(1)} MB';

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    _ratio = MediaQuery.devicePixelRatioOf(context);
    final size = _size;
    Widget button(String tip, IconData icon, VoidCallback onPressed) =>
        IconButton(
            tooltip: tip,
            iconSize: 18,
            onPressed: size == null ? null : onPressed,
            icon: Icon(icon));
    return Column(children: [
      Expanded(
        child: LayoutBuilder(builder: (context, box) {
          _window = box.biggest;
          if (size == null) {
            return Center(
                child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(_problem ?? '')));
          }
          final zoom = _zoom ?? _fit;
          final shown = _shown(zoom);
          _at = _inside(_at, zoom);
          // More points than this only cost memory.
          final long = max(size.width, size.height);
          return Listener(
            onPointerSignal: _wheel,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanUpdate: (d) => _move(d.delta),
              child: MouseRegion(
                cursor: shown.width > _window.width + 1 ||
                        shown.height > _window.height + 1
                    ? SystemMouseCursors.move
                    : MouseCursor.defer,
                child: ClipRect(
                  child: Stack(fit: StackFit.expand, children: [
                    Positioned.fromRect(
                      rect: Rect.fromCenter(
                          center: _window.center(_at),
                          width: shown.width,
                          height: shown.height),
                      child: CustomPaint(
                        painter: _Checkers(
                            scheme.brightness == Brightness.dark),
                        child: Image.memory(
                          widget.bytes,
                          fit: BoxFit.fill,
                          gaplessPlayback: true,
                          cacheWidth: long > 8192
                              ? (size.width * 8192 / long).round()
                              : null,
                          filterQuality: zoom >= 2
                              ? FilterQuality.none
                              : FilterQuality.medium,
                          errorBuilder: (_, _, _) => const Center(
                              child: Text('This image is damaged.')),
                        ),
                      ),
                    ),
                  ]),
                ),
              ),
            ),
          );
        }),
      ),
      const Divider(height: 1),
      Padding(
        padding: const EdgeInsets.only(left: 12),
        child: Row(children: [
          Expanded(
            child: Text(
                [
                  if (size != null)
                    '${size.width.round()} × ${size.height.round()} pixels',
                  _bytes(widget.bytes.length),
                ].join(', '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall),
          ),
          button('Smaller (Ctrl+wheel)', Icons.remove, () => _zoomBy(1 / 1.25)),
          button('Larger (Ctrl+wheel)', Icons.add, () => _zoomBy(1.25)),
          button('Fit in the window', Icons.fit_screen_outlined,
              () => setState(() {
                    _zoom = null;
                    _at = Offset.zero;
                  })),
        ]),
      ),
    ]);
  }
}

/// Shows where a picture is see-through.
class _Checkers extends CustomPainter {
  const _Checkers(this.dark);
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final all = Offset.zero & size;
    // Only the part on the screen: a picture can be much larger.
    final part = canvas.getLocalClipBounds().intersect(all);
    if (part.isEmpty) return;
    // Never very many squares, even if that part is not known.
    final side = max(10.0, sqrt(part.width * part.height / 50000));
    canvas
      ..save()
      ..clipRect(all)
      ..drawRect(part,
          Paint()..color = dark ? const Color(0xFF3A3A3A) : Colors.white);
    final other = Paint()
      ..color = dark ? const Color(0xFF4A4A4A) : const Color(0xFFDDDDDD);
    for (var y = (part.top / side).floor(); y * side < part.bottom; y++) {
      for (var x = (part.left / side).floor(); x * side < part.right; x++) {
        if ((x + y).isOdd) {
          canvas.drawRect(
              Rect.fromLTWH(x * side, y * side, side, side), other);
        }
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_Checkers old) => old.dark != dark;
}
