import 'dart:ffi';

import 'package:ffi/ffi.dart';

/// A Windows job object: holds a process and everything it starts, so that
/// all of it can be ended together. `taskkill /T` is not enough, because it
/// loses track of a program once the process that started it has exited.
///
/// Windows ends what is in it when the job is closed. That also happens when
/// this app crashes or is ended by force.
class WindowsJob {
  WindowsJob._(this._handle);
  final int _handle;
  bool _closed = false;

  static final _kernel = DynamicLibrary.open('kernel32.dll');
  static final _create = _kernel.lookupFunction<
      IntPtr Function(Pointer<Void>, Pointer<Void>),
      int Function(Pointer<Void>, Pointer<Void>)>('CreateJobObjectW');
  static final _set = _kernel.lookupFunction<
      Int32 Function(IntPtr, Int32, Pointer<Uint8>, Uint32),
      int Function(int, int, Pointer<Uint8>, int)>('SetInformationJobObject');
  static final _open = _kernel.lookupFunction<
      IntPtr Function(Uint32, Int32, Uint32),
      int Function(int, int, int)>('OpenProcess');
  static final _assign = _kernel.lookupFunction<
      Int32 Function(IntPtr, IntPtr),
      int Function(int, int)>('AssignProcessToJobObject');
  static final _terminate = _kernel.lookupFunction<
      Int32 Function(IntPtr, Uint32),
      int Function(int, int)>('TerminateJobObject');
  static final _close = _kernel.lookupFunction<Int32 Function(IntPtr),
      int Function(int)>('CloseHandle');

  /// Null when Windows does not allow it, for example if the process has
  /// already ended. Programs it started before this call are not included.
  static WindowsJob? around(int pid) {
    const setQuotaAndTerminate = 0x0100 | 0x0001;
    final process = _open(setQuotaAndTerminate, 0, pid);
    if (process == 0) return null;
    try {
      final job = _create(nullptr, nullptr);
      if (job == 0) return null;
      if (_endWithJob(job, true) && _assign(job, process) != 0) {
        return WindowsJob._(job);
      }
      _close(job);
      return null;
    } finally {
      _close(process);
    }
  }

  /// Sets whether closing [job] ends its programs.
  static bool _endWithJob(int job, bool end) {
    // JOBOBJECT_EXTENDED_LIMIT_INFORMATION, with LimitFlags after two 64-bit
    // numbers. Everything else stays 0, which means no limit.
    const size = 144, extendedLimits = 9, killOnJobClose = 0x2000;
    final info = calloc<Uint8>(size);
    try {
      (info + 16).cast<Uint32>().value = end ? killOnJobClose : 0;
      return _set(job, extendedLimits, info, size) != 0;
    } finally {
      calloc.free(info);
    }
  }

  /// Ends every process in the job. False when that did not work.
  bool terminate() => !_closed && _terminate(_handle, 1) != 0;

  /// Closes the job and ends what is still in it.
  void close() {
    if (_closed) return;
    _closed = true;
    _close(_handle);
  }

  /// Lets go of the job. Programs still in it keep running, such as a build
  /// server that makes the next build faster.
  void release() {
    if (_closed) return;
    _endWithJob(_handle, false);
    close();
  }
}
