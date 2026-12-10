import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

/// Memory installed in this computer, in bytes, on Windows and macOS; null
/// on every other platform or when it cannot be read.
int? readInstalledMemoryBytes() {
  try {
    if (Platform.isWindows) return _windows();
    if (Platform.isMacOS) return _macOS();
  } on Object {
    return null;
  }
  return null;
}

const _gibibyte = 1024 * 1024 * 1024;

int? _windows() {
  // The modules installed, as the firmware lists them. The memory Windows can
  // use is smaller by what the hardware reserves: a 16 GB computer with
  // integrated graphics may show 15.8 GB, or less.
  final kilobytes = calloc<Uint64>();
  try {
    if (GetPhysicallyInstalledSystemMemory(kilobytes) != 0) {
      return kilobytes.value * 1024;
    }
  } finally {
    calloc.free(kilobytes);
  }
  // Some virtual machines list no modules. Usable memory rounded up to whole
  // GiB is then the closest guess.
  final status = calloc<MEMORYSTATUSEX>();
  try {
    status.ref.dwLength = sizeOf<MEMORYSTATUSEX>();
    if (GlobalMemoryStatusEx(status) == 0) return null;
    final usable = status.ref.ullTotalPhys;
    return (usable + _gibibyte - 1) ~/ _gibibyte * _gibibyte;
  } finally {
    calloc.free(status);
  }
}

typedef _SysctlByNameNative = Int32 Function(
  Pointer<Utf8>,
  Pointer<Void>,
  Pointer<Size>,
  Pointer<Void>,
  Size,
);
typedef _SysctlByName = int Function(
  Pointer<Utf8>,
  Pointer<Void>,
  Pointer<Size>,
  Pointer<Void>,
  int,
);

int? _macOS() {
  final sysctlbyname = DynamicLibrary.process()
      .lookupFunction<_SysctlByNameNative, _SysctlByName>('sysctlbyname');
  final name = 'hw.memsize'.toNativeUtf8();
  final value = calloc<Uint64>();
  final size = calloc<Size>()..value = sizeOf<Uint64>();
  try {
    if (sysctlbyname(name, value.cast(), size, nullptr, 0) != 0) return null;
    return value.value;
  } finally {
    calloc.free(name);
    calloc.free(value);
    calloc.free(size);
  }
}
