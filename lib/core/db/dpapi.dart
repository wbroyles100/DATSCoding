import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

final class _Blob extends Struct {
  @Uint32()
  external int size;
  external Pointer<Uint8> data;
}

typedef _Native = Int32 Function(Pointer<_Blob>, Pointer<Void>, Pointer<Void>,
    Pointer<Void>, Pointer<Void>, Uint32, Pointer<_Blob>);
typedef _Dart = int Function(Pointer<_Blob>, Pointer<Void>, Pointer<Void>,
    Pointer<Void>, Pointer<Void>, int, Pointer<_Blob>);

/// Encrypts [text] so that only this Windows user on this PC can read it.
/// Null when Windows cannot.
String? protect(String text) {
  final out = _call('CryptProtectData', utf8.encode(text));
  return out == null ? null : base64.encode(out);
}

/// The text given to [protect], or null when it cannot be read here.
String? unprotect(String protected) {
  try {
    final out = _call('CryptUnprotectData', base64.decode(protected));
    return out == null ? null : utf8.decode(out);
  } on FormatException {
    return null;
  }
}

Uint8List? _call(String name, Uint8List input) {
  const noQuestions = 1; // CRYPTPROTECT_UI_FORBIDDEN
  final call =
      DynamicLibrary.open('crypt32.dll').lookupFunction<_Native, _Dart>(name);
  final free = DynamicLibrary.open('kernel32.dll').lookupFunction<
      Pointer<Void> Function(Pointer<Void>),
      Pointer<Void> Function(Pointer<Void>)>('LocalFree');
  final a = calloc<_Blob>();
  final b = calloc<_Blob>();
  final bytes = calloc<Uint8>(input.length + 1);
  try {
    bytes.asTypedList(input.length).setAll(0, input);
    a.ref
      ..size = input.length
      ..data = bytes;
    if (call(a, nullptr, nullptr, nullptr, nullptr, noQuestions, b) == 0) {
      return null;
    }
    final result = b.ref.data.asTypedList(b.ref.size);
    final copy = Uint8List.fromList(result);
    result.fillRange(0, result.length, 0);
    free(b.ref.data.cast());
    return copy;
  } finally {
    bytes.asTypedList(input.length).fillRange(0, input.length, 0);
    calloc
      ..free(bytes)
      ..free(a)
      ..free(b);
  }
}
