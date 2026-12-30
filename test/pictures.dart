// Pictures for tests.
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

/// A PNG with a red and a blue half.
Future<Uint8List> picture(int width, int height) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder)
    ..drawRect(ui.Rect.fromLTWH(0, 0, width / 2, height / 1),
        ui.Paint()..color = const ui.Color(0xFFD03030))
    ..drawCircle(ui.Offset(width * .7, height / 2), height / 3,
        ui.Paint()..color = const ui.Color(0xFF3060D0));
  final image = await recorder.endRecording().toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

/// Two by two points, 24 bits each.
final bmp = Uint8List.fromList([
  0x42, 0x4d, 70, 0, 0, 0, 0, 0, 0, 0, 54, 0, 0, 0, //
  40, 0, 0, 0, 2, 0, 0, 0, 2, 0, 0, 0, 1, 0, 24, 0, 0, 0, 0, 0, 16, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, //
  0, 0, 255, 0, 255, 0, 0, 0, 255, 0, 0, 255, 255, 255, 0, 0,
]);

/// Says that it has 30000 by 30000 points, with next to nothing in it.
final hugePng = base64Decode('iVBORw0KGgoAAAANSUhEUgAAdTAAAHUwAQAAAABOXMUXAAAADElEQVR4nGNgoD0AAABkAAGGZDw1AAAAAElFTkSuQmCC');

final gif = base64Decode('R0lGODlhAQABAIAAAP8AAAAAACwAAAAAAQABAAACAkQBADs=');
final webp = base64Decode('UklGRiQAAABXRUJQVlA4IBgAAAAwAQCdASoBAAEAAUAmJaQAA3AA/v3AgAA=');
final ico = base64Decode('AAABAAEAAgIAAAEAIABAAAAAFgAAACgAAAACAAAABAAAAAEAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAP//AAD//wAA//8AAP//AAAAAAAAAAA=');
