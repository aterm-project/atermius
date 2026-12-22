import 'package:flutter/foundation.dart';

/// One local disk or folder of a running session.
@immutable
class DesktopDrive {
  const DesktopDrive({
    required this.path,
    required this.name,
    this.mapped = false,
    this.folder = false,
  });

  /// Local path; identifies the entry.
  final String path;

  /// Share name the remote computer shows under `\\tsclient`.
  final String name;

  /// Whether the remote computer has it now.
  final bool mapped;

  /// A folder saved on the Host, not a volume of this device.
  final bool folder;

  DesktopDrive copyWith({String? name, bool? mapped}) => DesktopDrive(
    path: path,
    name: name ?? this.name,
    mapped: mapped ?? this.mapped,
    folder: folder,
  );

  @override
  bool operator ==(Object other) =>
      other is DesktopDrive &&
      other.path == path &&
      other.name == name &&
      other.mapped == mapped &&
      other.folder == folder;
  @override
  int get hashCode => Object.hash(path, name, mapped, folder);
  @override
  String toString() => 'DesktopDrive($name, $path, mapped: $mapped)';
}

/// Why a USB device cannot be handed to the remote computer.
enum DesktopUsbBlock {
  none,

  /// A driver of this system uses it, and it cannot be taken over.
  systemDriver,

  /// Keyboard, mouse or another input device this computer is used with.
  input,

  /// A hub.
  hub,

  /// A USB stick or card reader: it appears as a disk instead.
  storage,

  /// The system permission was refused.
  permission,

  /// The device could not be opened.
  failed,

  /// Not plugged in.
  absent,
}

/// One USB device (by vendor and product id, the form the Host stores).
@immutable
class DesktopUsbDevice {
  const DesktopUsbDevice({
    required this.id,
    this.name = '',
    this.manufacturer = '',
    this.redirected = false,
    this.block = DesktopUsbBlock.none,
  });

  /// `vvvv:pppp`, lower case.
  final String id;
  final String name, manufacturer;

  /// The remote computer has it now.
  final bool redirected;

  /// [DesktopUsbBlock.none] when it can be handed over.
  final DesktopUsbBlock block;

  String get label {
    final text = [manufacturer, name]
        .where((part) => part.isNotEmpty)
        .join(' ');
    return text.isEmpty ? id : text;
  }

  DesktopUsbDevice copyWith({bool? redirected, DesktopUsbBlock? block}) =>
      DesktopUsbDevice(
        id: id,
        name: name,
        manufacturer: manufacturer,
        redirected: redirected ?? this.redirected,
        block: block ?? this.block,
      );

  @override
  bool operator ==(Object other) =>
      other is DesktopUsbDevice &&
      other.id == id &&
      other.name == name &&
      other.manufacturer == manufacturer &&
      other.redirected == redirected &&
      other.block == block;
  @override
  int get hashCode =>
      Object.hash(id, name, manufacturer, redirected, block);
  @override
  String toString() => 'DesktopUsbDevice($id, redirected: $redirected, $block)';
}

/// What carries out the changes of [DesktopDevices] for the current
/// connection.
abstract interface class DesktopDeviceHandler {
  /// False when it did not happen.
  Future<bool> setDrive(DesktopDrive drive, bool mapped);
  Future<bool> setUsb(DesktopUsbDevice device, bool redirected);

  /// Reads the local devices again (a menu is being opened).
  Future<void> refresh();
}

/// Disks and USB devices of one remote desktop session. The session owns it;
/// the connection that can change devices while running sets [handler] and
/// publishes the lists; buttons read them and call [setDrive] / [setUsb].
class DesktopDevices extends ChangeNotifier {
  List<DesktopDrive> _drives = const [];
  List<DesktopUsbDevice> _usb = const [];
  DesktopDeviceHandler? _handler;
  bool _unsupported = false;
  bool _disposed = false;

  /// Local disks and folders: the ones mapped now and the ones that could be.
  List<DesktopDrive> get drives => _drives;

  /// USB devices plugged into this device (empty where USB is not offered).
  List<DesktopUsbDevice> get usb => _usb;

  /// Whether devices can be changed in the running session.
  bool get live => _handler != null;

  /// This connection path cannot carry devices at all (browser, gateway).
  bool get unsupported => _unsupported;

  set unsupported(bool value) {
    if (_unsupported == value || _disposed) return;
    _unsupported = value;
    notifyListeners();
  }

  /// Set when a connection can change devices; null when it ended, which
  /// also empties the lists.
  set handler(DesktopDeviceHandler? value) {
    if (identical(_handler, value) || _disposed) return;
    _handler = value;
    if (value == null) {
      _drives = const [];
      _usb = const [];
    }
    notifyListeners();
  }

  DesktopDeviceHandler? get handler => _handler;

  void publish({
    List<DesktopDrive>? drives,
    List<DesktopUsbDevice>? usb,
  }) {
    if (_disposed) return;
    var changed = false;
    if (drives != null && !listEquals(drives, _drives)) {
      _drives = List.unmodifiable(drives);
      changed = true;
    }
    if (usb != null && !listEquals(usb, _usb)) {
      _usb = List.unmodifiable(usb);
      changed = true;
    }
    if (changed) notifyListeners();
  }

  Future<bool> setDrive(DesktopDrive drive, bool mapped) async =>
      await _handler?.setDrive(drive, mapped) ?? false;

  Future<bool> setUsb(DesktopUsbDevice device, bool redirected) async =>
      await _handler?.setUsb(device, redirected) ?? false;

  Future<void> refresh() async => _handler?.refresh();

  @override
  void dispose() {
    _disposed = true;
    _handler = null;
    super.dispose();
  }
}
