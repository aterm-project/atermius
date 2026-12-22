import 'package:flutter/services.dart';

import 'desktop_devices.dart';
import 'rdp_usb_stub.dart'
    if (dart.library.io) 'rdp_usb_io.dart'
    as platform;

/// The USB devices of this device, for redirection over the built-in engine.
abstract interface class RdpUsbSource {
  /// Devices plugged in now, each with why it cannot be handed over.
  Future<List<DesktopUsbDevice>> list();

  /// Takes the device for redirection: the open descriptor on Android, -1
  /// where the engine opens it itself. [ask] allows a permission dialog.
  /// Throws [RdpUsbRefused] without permission.
  Future<int> open(String id, {required bool ask});

  /// Gives back what [open] took.
  Future<void> close(String id);
}

class RdpUsbRefused implements Exception {}

/// Null where this system cannot redirect USB devices.
RdpUsbSource? platformRdpUsbSource() => platform.rdpUsbSource();

/// Android: a disk was mounted or removed, or a USB device plugged or pulled.
/// Null where the system reports nothing and the lists are compared instead.
Stream<void>? platformRdpDeviceChanges() => platform.rdpDeviceChanges();

/// The engine's `aterm_rdp_usb_list` and the Android channel report the same
/// block numbers, in the order of [DesktopUsbBlock].
DesktopUsbBlock rdpUsbBlockFrom(int value) =>
    value >= 0 && value <= DesktopUsbBlock.storage.index
    ? DesktopUsbBlock.values[value]
    : DesktopUsbBlock.systemDriver;

final _usbId = RegExp(r'^[0-9a-f]{4}:[0-9a-f]{4}$');

/// Lines of `vvvv:pppp\tblock\tmanufacturer\tproduct`.
List<DesktopUsbDevice> parseRdpUsbList(String text) => [
  for (final line in text.split('\n'))
    if (line.split('\t') case [
      final id,
      final block,
      final manufacturer,
      final name,
    ] when _usbId.hasMatch(id))
      DesktopUsbDevice(
        id: id,
        manufacturer: manufacturer.trim(),
        name: name.trim(),
        block: rdpUsbBlockFrom(int.tryParse(block) ?? -1),
      ),
];

/// The Android channel's `list` answer.
List<DesktopUsbDevice> rdpUsbDevicesFrom(List<Object?>? raw) => [
  for (final value in raw ?? const [])
    if (value case {'id': final String id, 'block': final int block}
        when _usbId.hasMatch(id))
      DesktopUsbDevice(
        id: id,
        manufacturer: value['manufacturer'] as String? ?? '',
        name: value['name'] as String? ?? '',
        block: rdpUsbBlockFrom(block),
      ),
];

const rdpUsbChannel = MethodChannel('atermius/rdp_usb');
