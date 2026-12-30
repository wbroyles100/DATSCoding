import 'dart:ffi';
import 'dart:math';

import 'package:ffi/ffi.dart';

/// A signal that another process can wait for, by its name. Without [resets]
/// it stays on until [reset].
class WindowsEvent {
  WindowsEvent._(this.name, this._handle);
  final String name;
  final int _handle;

  static final _kernel = DynamicLibrary.open('kernel32.dll');
  static final _create = _kernel.lookupFunction<
      IntPtr Function(Pointer<Void>, Int32, Int32, Pointer<Utf16>),
      int Function(Pointer<Void>, int, int, Pointer<Utf16>)>('CreateEventW');
  static final _set = _one('SetEvent');
  static final _reset = _one('ResetEvent');
  static final _close = _one('CloseHandle');
  static int Function(int) _one(String name) => _kernel
      .lookupFunction<Int32 Function(IntPtr), int Function(int)>(name);

  factory WindowsEvent({bool resets = false}) {
    final r = Random.secure();
    final id = [for (var i = 0; i < 4; i++) r.nextInt(1 << 32)].join('-');
    final name = 'Local\\DatsCoding-$id';
    final p = name.toNativeUtf16();
    try {
      return WindowsEvent._(name, _create(nullptr, resets ? 0 : 1, 0, p));
    } finally {
      calloc.free(p);
    }
  }

  void set() => _set(_handle);
  void reset() => _reset(_handle);
  void close() => _close(_handle);
}
