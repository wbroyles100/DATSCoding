import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// Whether "Animation effects" is on in the settings of Windows. Tests set it.
bool windowsAnimates = () {
  if (!Platform.isWindows) return true;
  const clientAreaAnimation = 0x1042;
  final ask = DynamicLibrary.open('user32.dll').lookupFunction<
      Int32 Function(Uint32, Uint32, Pointer<Int32>, Uint32),
      int Function(int, int, Pointer<Int32>, int)>('SystemParametersInfoW');
  final on = calloc<Int32>()..value = 1;
  try {
    ask(clientAreaAnimation, 0, on, 0);
    return on.value != 0;
  } finally {
    calloc.free(on);
  }
}();
