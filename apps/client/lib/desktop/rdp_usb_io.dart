import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'desktop_devices.dart';
import 'direct/rdp_io.dart' show rdpUsbList;
import 'rdp_usb.dart';

RdpUsbSource? rdpUsbSource() => Platform.isWindows
    ? _WindowsUsb()
    : Platform.isAndroid
    ? _AndroidUsb()
    : null;

StreamController<void>? _changes;

Stream<void>? rdpDeviceChanges() {
  if (!Platform.isAndroid) return null;
  return (_changes ??= () {
    final controller = StreamController<void>.broadcast();
    rdpUsbChannel.setMethodCallHandler((call) async {
      if (call.method == 'changed') controller.add(null);
    });
    return controller;
  }()).stream;
}

/// The engine lists the devices and opens the chosen one itself.
class _WindowsUsb implements RdpUsbSource {
  @override
  Future<List<DesktopUsbDevice>> list() async =>
      parseRdpUsbList(rdpUsbList() ?? (throw StateError('No USB list')));
  @override
  Future<int> open(String id, {required bool ask}) async => -1;
  @override
  Future<void> close(String id) async {}
}

/// `UsbManager` lists, asks for permission and holds the open connection.
class _AndroidUsb implements RdpUsbSource {
  @override
  Future<List<DesktopUsbDevice>> list() async => rdpUsbDevicesFrom(
    await rdpUsbChannel.invokeListMethod<Object?>('list'),
  );

  @override
  Future<int> open(String id, {required bool ask}) async {
    try {
      final fd = await rdpUsbChannel.invokeMethod<int>('open', {
        'id': id,
        'ask': ask,
      });
      return fd ?? (throw StateError('No descriptor'));
    } on PlatformException catch (error) {
      if (error.code == 'permission') throw RdpUsbRefused();
      rethrow;
    }
  }

  @override
  Future<void> close(String id) async {
    try {
      await rdpUsbChannel.invokeMethod<void>('close', {'id': id});
    } on PlatformException {
      // Already gone with the device.
    }
  }
}
