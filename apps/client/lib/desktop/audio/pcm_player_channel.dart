import 'dart:async';

import 'package:flutter/services.dart';

import 'pcm_queue.dart';

/// Android (`PcmAudio.kt`), macOS and iOS (`PcmAudio.swift` in the runners).
/// The platform side queues without blocking and keeps one output per id.
class ChannelPcmPlayer extends QueuedPcmPlayer {
  ChannelPcmPlayer({super.clock});

  static const channel = MethodChannel('atermius/pcm_audio');

  int? _id;
  bool _closed = false;

  @override
  bool get scalesSamples => false;

  @override
  Future<bool> openDevice(int rate, int channels) async {
    try {
      final id = await channel.invokeMethod<int>('open', {
        'rate': rate,
        'channels': channels,
      });
      if (id == null) return false;
      _id = id;
      if (_closed) {
        closeDevice();
        return false;
      }
      return true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  void _call(String method, [Map<String, Object> arguments = const {}]) {
    final id = _id;
    if (id == null) return;
    unawaited(
      channel
          .invokeMethod<void>(method, {'id': id, ...arguments})
          .catchError((Object _) {}),
    );
  }

  @override
  void write(Uint8List pcm) => _call('write', {'data': pcm});
  @override
  void flush() => _call('flush');
  @override
  void applyGain(double gain) => _call('gain', {'gain': gain});

  @override
  void closeDevice() {
    _closed = true;
    _call('close');
    _id = null;
  }
}
