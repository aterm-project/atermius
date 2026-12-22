import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'pcm_queue.dart';

@Packed(1)
final class _WaveFormat extends Struct {
  @Uint16()
  external int formatTag;
  @Uint16()
  external int channels;
  @Uint32()
  external int samplesPerSec;
  @Uint32()
  external int avgBytesPerSec;
  @Uint16()
  external int blockAlign;
  @Uint16()
  external int bitsPerSample;
  @Uint16()
  external int size;
}

final class _WaveHeader extends Struct {
  external Pointer<Uint8> data;
  @Uint32()
  external int length;
  @Uint32()
  external int recorded;
  @IntPtr()
  external int user;
  @Uint32()
  external int flags;
  @Uint32()
  external int loops;
  external Pointer<_WaveHeader> next;
  @IntPtr()
  external int reserved;
}

typedef _HandleNative = Uint32 Function(IntPtr);
typedef _Handle = int Function(int);
typedef _HeaderNative =
    Uint32 Function(IntPtr, Pointer<_WaveHeader>, Uint32);
typedef _Header = int Function(int, Pointer<_WaveHeader>, int);
typedef _OpenNative =
    Uint32 Function(
      Pointer<IntPtr>,
      Uint32,
      Pointer<_WaveFormat>,
      IntPtr,
      IntPtr,
      Uint32,
    );
typedef _Open =
    int Function(Pointer<IntPtr>, int, Pointer<_WaveFormat>, int, int, int);

/// The calls of `winmm.dll` used here. None of them waits for playback.
class _WinMm {
  _WinMm(DynamicLibrary library)
    : open = library.lookupFunction<_OpenNative, _Open>('waveOutOpen'),
      prepare = library.lookupFunction<_HeaderNative, _Header>(
        'waveOutPrepareHeader',
      ),
      write = library.lookupFunction<_HeaderNative, _Header>('waveOutWrite'),
      unprepare = library.lookupFunction<_HeaderNative, _Header>(
        'waveOutUnprepareHeader',
      ),
      reset = library.lookupFunction<_HandleNative, _Handle>('waveOutReset'),
      close = library.lookupFunction<_HandleNative, _Handle>('waveOutClose');

  final _Open open;
  final _Header prepare, write, unprepare;
  final _Handle reset, close;
}

/// Sound on Windows through waveOut, without a callback: finished buffers are
/// collected before the next one is queued.
class WaveOutPlayer extends QueuedPcmPlayer {
  WaveOutPlayer({super.clock});

  static const _mapper = 0xFFFFFFFF, _done = 1;

  _WinMm? _api;
  int _device = 0;
  final _queued = <Pointer<_WaveHeader>>[];

  @override
  bool get scalesSamples => true;

  @override
  Future<bool> openDevice(int rate, int channels) async {
    final handle = calloc<IntPtr>();
    final format = calloc<_WaveFormat>();
    try {
      final api = _WinMm(DynamicLibrary.open('winmm.dll'));
      format.ref
        ..formatTag = 1
        ..channels = channels
        ..samplesPerSec = rate
        ..avgBytesPerSec = rate * channels * 2
        ..blockAlign = channels * 2
        ..bitsPerSample = 16;
      if (api.open(handle, _mapper, format, 0, 0, 0) != 0) return false;
      _api = api;
      _device = handle.value;
      return true;
    } catch (_) {
      return false;
    } finally {
      calloc.free(handle);
      calloc.free(format);
    }
  }

  void _collect({bool all = false}) {
    final api = _api;
    if (api == null) return;
    _queued.removeWhere((header) {
      if (!all && header.ref.flags & _done == 0) return false;
      api.unprepare(_device, header, sizeOf<_WaveHeader>());
      calloc.free(header.ref.data);
      calloc.free(header);
      return true;
    });
  }

  @override
  void write(Uint8List pcm) {
    final api = _api;
    if (api == null) return;
    _collect();
    if (_queued.length >= 256) return;
    final header = calloc<_WaveHeader>();
    final data = calloc<Uint8>(pcm.length);
    data.asTypedList(pcm.length).setAll(0, pcm);
    header.ref
      ..data = data
      ..length = pcm.length;
    final size = sizeOf<_WaveHeader>();
    if (api.prepare(_device, header, size) == 0) {
      if (api.write(_device, header, size) == 0) {
        _queued.add(header);
        return;
      }
      api.unprepare(_device, header, size);
    }
    calloc.free(data);
    calloc.free(header);
  }

  @override
  void flush() {
    final api = _api;
    if (api == null) return;
    // Marks every queued buffer as done.
    api.reset(_device);
    _collect(all: true);
  }

  @override
  void closeDevice() {
    final api = _api;
    if (api == null) return;
    flush();
    api.close(_device);
    _api = null;
  }
}
