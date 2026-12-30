import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'images.dart';

/// The pictures on the clipboard of Windows, or none. Flutter itself only
/// reads text. When there is text too, as from a spreadsheet, the text wins.
List<Uint8List> clipboardImages() {
  if (!Platform.isWindows) return const [];
  final user = DynamicLibrary.open('user32.dll');
  final kernel = DynamicLibrary.open('kernel32.dll');
  final open = user.lookupFunction<Int32 Function(IntPtr), int Function(int)>(
      'OpenClipboard');
  final close =
      user.lookupFunction<Int32 Function(), int Function()>('CloseClipboard');
  final has = user.lookupFunction<Int32 Function(Uint32), int Function(int)>(
      'IsClipboardFormatAvailable');
  final get = user.lookupFunction<IntPtr Function(Uint32), int Function(int)>(
      'GetClipboardData');
  final register = user.lookupFunction<Uint32 Function(Pointer<Utf16>),
      int Function(Pointer<Utf16>)>('RegisterClipboardFormatW');
  final lock = kernel.lookupFunction<Pointer<Uint8> Function(IntPtr),
      Pointer<Uint8> Function(int)>('GlobalLock');
  final unlock = kernel
      .lookupFunction<Int32 Function(IntPtr), int Function(int)>('GlobalUnlock');
  final size = kernel
      .lookupFunction<IntPtr Function(IntPtr), int Function(int)>('GlobalSize');

  const dib = 8, text = 13, files = 15;
  Uint8List? read(int format) {
    if (has(format) == 0) return null;
    final h = get(format);
    if (h == 0) return null;
    final length = size(h);
    if (length <= 0 || length > maxImageBytes * 4) return null;
    final at = lock(h);
    if (at == nullptr) return null;
    try {
      return Uint8List.fromList(at.asTypedList(length));
    } finally {
      unlock(h);
    }
  }

  if (has(text) != 0 || open(0) == 0) return const [];
  try {
    final name = 'PNG'.toNativeUtf16();
    final png = read(register(name));
    malloc.free(name);
    if (png != null && imageType(png) == 'png') return [png];
    if (read(files) case final list?) return imageFiles(droppedPaths(list));
    if (read(dib) case final d?) return [?bmpFromDib(d)];
    return const [];
  } finally {
    close();
  }
}

/// The contents of those of [paths] that are pictures.
List<Uint8List> imageFiles(List<String> paths) => [
      for (final path in paths)
        if (isImagePath(path))
          ?() {
            try {
              final f = File(path);
              return f.lengthSync() > maxImageBytes ? null : f.readAsBytesSync();
            } on FileSystemException {
              return null;
            }
          }(),
    ];

/// Reads Windows' DROPFILES: where the names start, and whether they are
/// UTF-16; then the names, each with a zero at its end.
List<String> droppedPaths(Uint8List b) {
  if (b.length < 22) return const [];
  final data = ByteData.sublistView(b);
  final start = data.getUint32(0, Endian.little);
  if (data.getUint32(16, Endian.little) == 0) return const [];
  final out = <String>[];
  final name = <int>[];
  for (var i = start; i + 1 < b.length; i += 2) {
    final c = data.getUint16(i, Endian.little);
    if (c != 0) {
      name.add(c);
    } else if (name.isEmpty) {
      break;
    } else {
      out.add(String.fromCharCodes(name));
      name.clear();
    }
  }
  return out;
}

/// Puts the file header in front that the clipboard leaves out. Null when it
/// is damaged.
Uint8List? bmpFromDib(Uint8List dib) {
  if (dib.length < 40) return null;
  final d = ByteData.sublistView(dib);
  final header = d.getUint32(0, Endian.little);
  if (header < 40 || header > dib.length) return null;
  final bits = d.getUint16(14, Endian.little);
  final packing = d.getUint32(16, Endian.little);
  var colors = d.getUint32(32, Endian.little);
  if (colors == 0 && bits <= 8) colors = 1 << bits;
  final masks = header != 40 ? 0 : (packing == 3 ? 12 : (packing == 6 ? 16 : 0));
  final start = 14 + header + masks + colors * 4;
  if (colors > 256 || start > dib.length + 14) return null;
  final out = Uint8List(14 + dib.length)
    ..[0] = 0x42
    ..[1] = 0x4d
    ..setRange(14, 14 + dib.length, dib);
  ByteData.sublistView(out)
    ..setUint32(2, out.length, Endian.little)
    ..setUint32(10, start, Endian.little);
  return out;
}
