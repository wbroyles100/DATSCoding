import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'workspace.dart';

/// A picture that goes with a message.
class ChatImage {
  ChatImage(this.bytes, this.type, this.name);
  final Uint8List bytes;

  /// "png", "jpeg", "gif", or "webp".
  final String type;

  /// The name of its file, beside the chat.
  final String name;
  String get mime => 'image/$type';

  static const maxPerMessage = 10;
}

/// The files that the image viewer opens.
bool isImagePath(String path) => const {
      '.png', '.jpg', '.jpeg', '.gif', '.webp', '.bmp', '.ico', //
    }.contains(p.extension(path).toLowerCase());

const maxImageBytes = 40 * 1024 * 1024;

/// What the bytes say they are, whatever the file is called.
String? imageType(Uint8List b) {
  bool at(int i, List<int> want) =>
      b.length >= i + want.length &&
      want.indexed.every((w) => b[i + w.$1] == w.$2);
  if (at(0, [0x89, 0x50, 0x4e, 0x47])) return 'png';
  if (at(0, [0xff, 0xd8, 0xff])) return 'jpeg';
  if (at(0, [0x47, 0x49, 0x46, 0x38])) return 'gif';
  if (at(0, [0x52, 0x49, 0x46, 0x46]) && at(8, [0x57, 0x45, 0x42, 0x50])) {
    return 'webp';
  }
  if (at(0, [0x42, 0x4d])) return 'bmp';
  if (at(0, [0, 0, 1, 0])) return 'ico';
  return null;
}

/// Width and height, read without unpacking the picture.
Future<(int, int)> imageSize(Uint8List bytes) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  try {
    final d = await ui.ImageDescriptor.encoded(buffer);
    final size = (d.width, d.height);
    d.dispose();
    return size;
  } finally {
    buffer.dispose();
  }
}

/// Unpacking needs four bytes for each point, however small the file is.
bool isHugeImage(int width, int height) => width * height > 100 * 1000 * 1000;

/// Makes a picture ready to be sent: of a kind that models read, and not larger
/// than they use. [gif] is whether a GIF may stay one.
Future<ChatImage> prepareImage(Uint8List bytes, {bool gif = true}) async {
  const maxSide = 2000, goodSide = 1568, maxBytes = 3500 * 1000;
  if (bytes.length > maxImageBytes) {
    throw ToolError('This image is larger than 40 MB.');
  }
  final type = imageType(bytes);
  final name = '${DateTime.now().microsecondsSinceEpoch}-'
      '${Random().nextInt(1 << 30)}';
  try {
    if (type == null) throw const FormatException();
    final (w, h) = await imageSize(bytes);
    if (isHugeImage(w, h)) {
      throw ToolError('This image is too large: $w × $h pixels.');
    }
    final sendable = type == 'png' ||
        type == 'jpeg' ||
        type == 'webp' ||
        (type == 'gif' && gif);
    if (sendable && max(w, h) <= maxSide && bytes.length <= maxBytes) {
      return ChatImage(
          bytes, type, '$name.${type == 'jpeg' ? 'jpg' : type}');
    }
    for (var side = min(goodSide, max(w, h)); ; side = side * 3 ~/ 4) {
      final codec = await ui.instantiateImageCodec(bytes,
          targetWidth: w >= h ? side : null, targetHeight: h > w ? side : null);
      final image = (await codec.getNextFrame()).image;
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      codec.dispose();
      final out = png!.buffer.asUint8List();
      if (out.length <= maxBytes || side < 200) {
        return ChatImage(out, 'png', '$name.png');
      }
    }
  } on ToolError {
    rethrow;
  } catch (_) {
    throw ToolError('This is not an image that can be used. PNG, JPEG, GIF, '
        'and WebP work.');
  }
}

/// The folder with the pictures of the chat that is saved in [chat].
Directory imagesOf(File chat) =>
    Directory('${p.withoutExtension(chat.path)}.images');

void saveImages(File? chat, List<ChatImage> images) {
  if (chat == null || images.isEmpty) return;
  try {
    final dir = imagesOf(chat)..createSync(recursive: true);
    for (final i in images) {
      File(p.join(dir.path, i.name)).writeAsBytesSync(i.bytes, flush: true);
    }
  } on FileSystemException catch (e) {
    debugPrint('Could not save the images: ${e.message}');
  }
}

/// Reads saved pictures again. Ones that are gone are left out.
List<ChatImage> loadImages(File chat, Object? names) => [
      if (names is List)
        for (final n in names)
          if (n is String && RegExp(r'^[\d-]+\.\w+$').hasMatch(n))
            ?_load(File(p.join(imagesOf(chat).path, n))),
    ];

ChatImage? _load(File f) {
  try {
    final bytes = f.readAsBytesSync();
    final type = imageType(bytes);
    return type == null ? null : ChatImage(bytes, type, p.basename(f.path));
  } on FileSystemException {
    return null;
  }
}
