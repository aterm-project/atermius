import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'pcm_queue.dart';

/// Sound on Linux through the PulseAudio simple API (also served by
/// PipeWire), loaded at run time so that the library stays optional. Its
/// writes block, so they run in an isolate of their own.
class PulsePlayer extends QueuedPcmPlayer {
  PulsePlayer({super.clock});

  SendPort? _worker;

  /// Raised by [flush]; the worker reads it directly, as it cannot take a
  /// message while it is inside a write.
  Pointer<Int32>? _epoch;
  bool _closed = false;

  @override
  bool get scalesSamples => true;

  @override
  Future<bool> openDevice(int rate, int channels) async {
    final ready = ReceivePort();
    final epoch = calloc<Int32>();
    try {
      await Isolate.spawn(_play, (ready.sendPort, rate, channels, epoch.address));
      final worker = await ready.first.timeout(const Duration(seconds: 10));
      if (worker is! SendPort) {
        calloc.free(epoch);
        return false;
      }
      _worker = worker;
      _epoch = epoch;
      if (_closed) {
        closeDevice();
        return false;
      }
      return true;
    } catch (_) {
      // A worker that answers late may still read the flag: left allocated.
      ready.close();
      return false;
    }
  }

  @override
  void write(Uint8List pcm) => _worker?.send((_epoch!.value, pcm));

  @override
  void flush() {
    final epoch = _epoch;
    if (epoch != null) epoch.value++;
  }

  @override
  void closeDevice() {
    _closed = true;
    flush();
    // The worker frees the flag.
    _epoch = null;
    _worker?.send(null);
    _worker = null;
  }
}

final class _SampleSpec extends Struct {
  @Int32()
  external int format;
  @Uint32()
  external int rate;
  @Uint8()
  external int channels;
}

final class _BufferAttr extends Struct {
  @Uint32()
  external int maxLength;
  @Uint32()
  external int targetLength;
  @Uint32()
  external int preBuffer;
  @Uint32()
  external int minRequest;
  @Uint32()
  external int fragmentSize;
}

typedef _NewNative =
    Pointer<Void> Function(
      Pointer<Utf8>,
      Pointer<Utf8>,
      Int32,
      Pointer<Utf8>,
      Pointer<Utf8>,
      Pointer<_SampleSpec>,
      Pointer<Void>,
      Pointer<_BufferAttr>,
      Pointer<Int32>,
    );
typedef _New =
    Pointer<Void> Function(
      Pointer<Utf8>,
      Pointer<Utf8>,
      int,
      Pointer<Utf8>,
      Pointer<Utf8>,
      Pointer<_SampleSpec>,
      Pointer<Void>,
      Pointer<_BufferAttr>,
      Pointer<Int32>,
    );

void _play((SendPort, int, int, int) start) {
  final (ready, rate, channels, epochAddress) = start;
  final epoch = Pointer<Int32>.fromAddress(epochAddress);
  final error = calloc<Int32>();
  final Pointer<Void> stream;
  final int Function(Pointer<Void>, Pointer<Uint8>, int, Pointer<Int32>) write;
  final int Function(Pointer<Void>, Pointer<Int32>) flush;
  final void Function(Pointer<Void>) free;
  try {
    final library = DynamicLibrary.open('libpulse-simple.so.0');
    final create = library.lookupFunction<_NewNative, _New>('pa_simple_new');
    write = library
        .lookupFunction<
          Int32 Function(Pointer<Void>, Pointer<Uint8>, Size, Pointer<Int32>),
          int Function(Pointer<Void>, Pointer<Uint8>, int, Pointer<Int32>)
        >('pa_simple_write');
    flush = library
        .lookupFunction<
          Int32 Function(Pointer<Void>, Pointer<Int32>),
          int Function(Pointer<Void>, Pointer<Int32>)
        >('pa_simple_flush');
    free = library
        .lookupFunction<
          Void Function(Pointer<Void>),
          void Function(Pointer<Void>)
        >('pa_simple_free');
    final spec = calloc<_SampleSpec>();
    spec.ref
      ..format =
          3 // PA_SAMPLE_S16LE
      ..rate = rate
      ..channels = channels;
    final bytesPerSecond = rate * channels * 2;
    const unset = 0xFFFFFFFF;
    final attr = calloc<_BufferAttr>();
    attr.ref
      ..maxLength = unset
      ..targetLength = bytesPerSecond ~/ 5
      ..preBuffer = bytesPerSecond ~/ 20
      ..minRequest = unset
      ..fragmentSize = unset;
    final name = 'Atermius'.toNativeUtf8();
    final label = 'Remote desktop'.toNativeUtf8();
    stream = create(
      nullptr,
      name,
      1, // PA_STREAM_PLAYBACK
      nullptr,
      label,
      spec,
      nullptr,
      attr,
      error,
    );
    calloc.free(spec);
    calloc.free(attr);
    calloc.free(name);
    calloc.free(label);
  } catch (_) {
    calloc.free(error);
    ready.send(null);
    return;
  }
  if (stream == nullptr) {
    calloc.free(error);
    ready.send(null);
    return;
  }
  final port = ReceivePort();
  var played = 0;
  port.listen((message) {
    if (message == null) {
      flush(stream, error);
      free(stream);
      calloc.free(error);
      calloc.free(epoch);
      port.close();
      return;
    }
    final (queuedAt, Uint8List pcm) = message as (int, Uint8List);
    final current = epoch.value;
    if (current != played) {
      played = current;
      flush(stream, error);
    }
    if (queuedAt != current) return;
    final data = calloc<Uint8>(pcm.length);
    data.asTypedList(pcm.length).setAll(0, pcm);
    write(stream, data, pcm.length, error);
    calloc.free(data);
  });
  ready.send(port.sendPort);
}
