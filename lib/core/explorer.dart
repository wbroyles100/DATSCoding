import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import 'workspace.dart';

/// Opens the folder [path] in File Explorer, or for a file, its folder with the
/// file selected. The file itself is never opened.
///
/// Windows gets the place as an item of its own and not as text, so that no
/// character in a name has a meaning, and nothing beside it can start instead,
/// such as "build.exe" for the folder "build".
Future<void> openInExplorer(String path) async {
  final type = FileSystemEntity.typeSync(path);
  if (type == FileSystemEntityType.notFound) {
    throw ToolError('"$path" is not there any more.');
  }
  if (!Platform.isWindows) throw ToolError('This works only in Windows.');
  final folder = type == FileSystemEntityType.directory;
  // Apart from the window, because Explorer can take a while.
  final ok = await Isolate.run(() => _show(path, folder));
  if (!ok) throw ToolError('File Explorer could not open "$path".');
}

bool _show(String path, bool folder) {
  final ole = DynamicLibrary.open('ole32.dll');
  final shell = DynamicLibrary.open('shell32.dll');
  final start = ole.lookupFunction<Int32 Function(Pointer<Void>, Uint32),
      int Function(Pointer<Void>, int)>('CoInitializeEx');
  final end =
      ole.lookupFunction<Void Function(), void Function()>('CoUninitialize');
  final free = ole.lookupFunction<Void Function(Pointer<Void>),
      void Function(Pointer<Void>)>('CoTaskMemFree');
  final parse = shell.lookupFunction<
      Int32 Function(Pointer<Utf16>, Pointer<Void>, Pointer<Pointer<Void>>,
          Uint32, Pointer<Uint32>),
      int Function(Pointer<Utf16>, Pointer<Void>, Pointer<Pointer<Void>>, int,
          Pointer<Uint32>)>('SHParseDisplayName');
  final select = shell.lookupFunction<
      Int32 Function(Pointer<Void>, Uint32, Pointer<Void>, Uint32),
      int Function(
          Pointer<Void>, int, Pointer<Void>, int)>('SHOpenFolderAndSelectItems');
  final execute = shell.lookupFunction<Int32 Function(Pointer<_Execute>),
      int Function(Pointer<_Execute>)>('ShellExecuteExW');

  const apartment = 2;
  final started = start(nullptr, apartment) >= 0;
  try {
    return using((arena) {
      final item = arena<Pointer<Void>>();
      if (parse(path.toNativeUtf16(allocator: arena), nullptr, item, 0,
              nullptr) <
          0) {
        return false;
      }
      try {
        if (!folder) return select(item.value, 0, nullptr, 0) >= 0;
        const isItem = 0x4, wait = 0x100, noMessages = 0x400;
        final e = arena<_Execute>();
        e.ref
          ..size = sizeOf<_Execute>()
          ..mask = isItem | wait | noMessages
          ..verb = 'explore'.toNativeUtf16(allocator: arena)
          ..show = 1
          ..item = item.value;
        return execute(e) != 0;
      } finally {
        free(item.value);
      }
    });
  } finally {
    if (started) end();
  }
}

/// SHELLEXECUTEINFOW
final class _Execute extends Struct {
  @Uint32()
  external int size;
  @Uint32()
  external int mask;
  external Pointer<Void> window;
  external Pointer<Utf16> verb;
  external Pointer<Utf16> file;
  external Pointer<Utf16> parameters;
  external Pointer<Utf16> directory;
  @Int32()
  external int show;
  external Pointer<Void> instance;
  external Pointer<Void> item;
  external Pointer<Utf16> itemClass;
  external Pointer<Void> key;
  @Uint32()
  external int hotKey;
  external Pointer<Void> icon;
  external Pointer<Void> process;
}
